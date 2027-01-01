// Copyright (c) 2026, the Dart project authors. Please see the AUTHORS file
// for details. All rights reserved. Use of this source code is governed by a
// BSD-style license that can be found in the LICENSE file.

import 'dart:async' show TimeoutException;
import 'dart:io';
import 'dart:typed_data' show BytesBuilder;

import 'package:code_assets/code_assets.dart';
import 'package:crypto/crypto.dart' show sha256;
import 'package:hooks/hooks.dart';

import 'hashes.dart' show fileHashes, releaseRepository, releaseTag;
import 'targets.dart'
    show libraryFileName, releaseAssetName, releaseAssetUrl, targetTripleFor;

/// Default timeout for opening a connection and receiving response headers.
const defaultConnectionTimeout = Duration(seconds: 30);

/// Default number of attempts (initial try + retries) for transient failures.
const defaultMaxAttempts = 4;

/// Default overall wall-clock deadline across all attempts and backoff sleeps.
const defaultTotalTimeout = Duration(minutes: 6);

/// How long to wait for a single response body to finish streaming.
const _downloadTimeout = Duration(minutes: 5);

/// Maximum `Retry-After` delay honored before clamping.
const _maxRetryAfter = Duration(seconds: 60);

const _checkoutHint =
    'To build boring locally from source instead, set '
    '`buildMode: checkout` in your pubspec.yaml under '
    '`hooks.user_defines.boring`.';

/// Resolves the cache location for [assetName] / [fileName] inside
/// [outputDirectoryShared], normalizing a missing trailing slash so the path
/// cannot escape into a sibling directory.
Uri cachedPrebuiltLibraryUri(
  Uri outputDirectoryShared, {
  required String assetName,
  required String fileName,
}) =>
    Directory.fromUri(outputDirectoryShared).uri
        .resolve('$releaseTag/$assetName/')
        .resolve(fileName);

/// Downloads and verifies the pre-built library for the target of [input] from
/// the GitHub release [releaseTag] of [releaseRepository], caching it in
/// [HookInput.outputDirectoryShared].
///
/// Throws a [BuildError] if no hash is registered in [fileHashes] for the
/// target, if downloading fails, or if the downloaded file's SHA-256 checksum
/// does not match [fileHashes].
Future<Uri> fetchPrebuiltLibrary(
  HookInput input, {
  required bool static,
}) async {
  final targetOS = input.config.code.targetOS;
  final targetArch = input.config.code.targetArchitecture;
  final iosSdk = targetOS == OS.iOS ? input.config.code.iOS.targetSdk : null;

  final assetRemoteName = releaseAssetName(
    targetOS,
    targetArch,
    iosSdk: iosSdk,
    static: static,
  );
  final expectedHash = fileHashes[assetRemoteName];

  if (expectedHash == null || expectedHash.isEmpty) {
    final target = targetTripleFor(targetOS, targetArch, iosSdk: iosSdk);
    throw BuildError(
      message:
          'No prebuilt boring binary is available for $target '
          '($assetRemoteName) in release $releaseTag of $releaseRepository.\n'
          '$_checkoutHint',
    );
  }

  final fileName = libraryFileName(targetOS, static: static);
  final cachedFile = File.fromUri(
    cachedPrebuiltLibraryUri(
      input.outputDirectoryShared,
      assetName: assetRemoteName,
      fileName: fileName,
    ),
  );
  if (await cachedFile.exists()) {
    final cachedHash = sha256
        .convert(await cachedFile.readAsBytes())
        .toString();
    if (cachedHash == expectedHash) {
      stdout.writeln(
        'boring: using cached prebuilt binary ($assetRemoteName).',
      );
      return cachedFile.uri;
    }
  }

  final binaryUrl = releaseAssetUrl(
    repository: releaseRepository,
    tag: releaseTag,
    assetName: assetRemoteName,
  );
  stdout.writeln('boring: fetching prebuilt binary from $binaryUrl...');

  final bytes = await downloadBytes(binaryUrl);
  final actualHash = sha256.convert(bytes).toString();

  if (actualHash != expectedHash) {
    throw BuildError(
      message:
          'SHA256 hash mismatch for prebuilt binary $assetRemoteName.\n'
          'Expected: $expectedHash\n'
          'Actual:   $actualHash\n'
          '$_checkoutHint',
    );
  }

  stdout.writeln('boring: verified SHA256 checksum ($actualHash).');

  await cachedFile.parent.create(recursive: true);
  await cachedFile.writeAsBytes(bytes);
  return cachedFile.uri;
}

/// Downloads [url] with retries on transient HTTP (`408`, `429`, rate-limit
/// `403`, `5xx`), network, or timeout errors, or throws a [BuildError] if the
/// download fails.
///
/// Requires [url] and any redirects to use the `https` scheme. Honors
/// `HTTPS_PROXY` environment variables, `Retry-After` headers (capped at 60s),
/// and an overall [totalTimeout] across all attempts.
Future<List<int>> downloadBytes(
  Uri url, {
  HttpClient? client,
  int maxAttempts = defaultMaxAttempts,
  Duration totalTimeout = defaultTotalTimeout,
  Future<void> Function(Duration) delay = Future<void>.delayed,
  DateTime Function() now = DateTime.now,
}) async {
  final ({int statusCode, List<int> bytes}) response;
  try {
    response = await fetchHttpWithRetry(
      url,
      client: client,
      maxAttempts: maxAttempts,
      totalTimeout: totalTimeout,
      delay: delay,
      now: now,
    );
  } on HttpFetchException catch (e) {
    throw BuildError(message: '${e.message}\n$_checkoutHint');
  }
  if (response.statusCode != HttpStatus.ok) {
    throw BuildError(
      message:
          'Failed to download prebuilt boring binary from $url '
          '(HTTP ${response.statusCode}).\n$_checkoutHint',
    );
  }
  return response.bytes;
}

/// Sends a `GET` request to [url] with exponential-backoff retries on transient
/// HTTP (`408`, `429`, `403` responses carrying `Retry-After` or
/// `x-ratelimit-remaining: 0`, and `5xx`), network, or timeout errors.
///
/// Honors `Retry-After` headers (delay-seconds or HTTP-date, capped at 60s)
/// before falling back to `1s`, `2s`, `4s`, and enforces an overall
/// [totalTimeout] across all attempts. Returns the non-retryable HTTP status
/// and body bytes (`200` or permanent status codes such as `404`), or throws an
/// [HttpFetchException] for non-`https` URLs, disallowed or excessive
/// redirects, or when retries or [totalTimeout] are exhausted.
///
/// Requires [url] to use the `https` scheme and follows redirects (such as
/// GitHub's to its release asset storage) only to `https` URLs.
Future<({int statusCode, List<int> bytes})> fetchHttpWithRetry(
  Uri url, {
  HttpClient? client,
  int maxAttempts = defaultMaxAttempts,
  Duration totalTimeout = defaultTotalTimeout,
  Future<void> Function(Duration) delay = Future<void>.delayed,
  DateTime Function() now = DateTime.now,
  String logPrefix = 'boring: ',
}) async {
  if (maxAttempts < 1) {
    throw RangeError.value(maxAttempts, 'maxAttempts', 'must be at least 1');
  }
  final ownsClient = client == null;
  final effectiveClient =
      client ??
      (HttpClient()
        ..connectionTimeout = defaultConnectionTimeout
        ..findProxy = HttpClient.findProxyFromEnvironment);
  final stopwatch = Stopwatch()..start();
  try {
    return await _runFetchLoop(
      effectiveClient,
      url,
      maxAttempts: maxAttempts,
      totalTimeout: totalTimeout,
      stopwatch: stopwatch,
      delay: delay,
      now: now,
      logPrefix: logPrefix,
    );
  } finally {
    if (ownsClient) {
      effectiveClient.close(force: true);
    }
  }
}

Future<({int statusCode, List<int> bytes})> _runFetchLoop(
  HttpClient client,
  Uri url, {
  required int maxAttempts,
  required Duration totalTimeout,
  required Stopwatch stopwatch,
  required Future<void> Function(Duration) delay,
  required DateTime Function() now,
  required String logPrefix,
}) async {
  for (var attempt = 1; ; attempt++) {
    Duration remaining() => totalTimeout - stopwatch.elapsed;
    if (remaining() <= Duration.zero) {
      throw HttpFetchException(
        'Timed out downloading from $url after ${totalTimeout.inSeconds}s.',
      );
    }
    try {
      return await _sendOnce(client, url, remaining: remaining, now: now);
    } on _RetryableDownloadFailure catch (failure) {
      final backoff = failure.retryAfter ?? _exponentialBackoff(attempt);
      if (attempt >= maxAttempts || remaining() <= backoff) {
        throw HttpFetchException(failure.message);
      }
      stdout.writeln(
        '$logPrefix${failure.summary}; retrying in ${backoff.inSeconds}s '
        '(attempt ${attempt + 1} of $maxAttempts)...',
      );
      await delay(backoff);
    }
  }
}

/// Sends a single `GET` request to [url], capping each await by the time
/// [remaining] in the overall deadline so that [fetchHttpWithRetry]'s
/// `totalTimeout` is strict.
Future<({int statusCode, List<int> bytes})> _sendOnce(
  HttpClient client,
  Uri url, {
  required Duration Function() remaining,
  required DateTime Function() now,
}) async {
  Duration capped(Duration limit) => _minDuration(limit, remaining());
  try {
    final response = await _fetchWithSecureRedirects(client, url, capped);
    final statusCode = response.statusCode;
    if (_isRetryableStatus(statusCode, response.headers)) {
      final retryAfter = _parseRetryAfter(response.headers, now);
      await response.drain<void>().timeout(capped(defaultConnectionTimeout));
      throw _RetryableDownloadFailure(
        message: 'Failed to download from $url (HTTP $statusCode).',
        summary: 'HTTP $statusCode from $url',
        retryAfter: retryAfter,
      );
    }
    if (statusCode != HttpStatus.ok) {
      await response.drain<void>().timeout(capped(defaultConnectionTimeout));
      return (statusCode: statusCode, bytes: const <int>[]);
    }
    final builder = BytesBuilder(copy: false);
    await response.forEach(builder.add).timeout(capped(_downloadTimeout));
    return (statusCode: statusCode, bytes: builder.takeBytes());
  } on IOException catch (e) {
    throw _RetryableDownloadFailure(
      message: 'Network error downloading from $url: $e',
      summary: 'network error from $url ($e)',
    );
  } on TimeoutException catch (e) {
    throw _RetryableDownloadFailure(
      message: 'Timed out downloading from $url: $e',
      summary: 'timeout from $url',
    );
  }
}

/// The most redirects [_fetchWithSecureRedirects] follows.
const _maxRedirects = 5;

final _delaySecondsPattern = RegExp(r'^\d+$');

/// Sends a `GET` request for [url] with [client] and follows redirects only to
/// `https` URLs, so that the download never leaves TLS, unlike [HttpClient]'s
/// own redirect handling, which also follows redirects to `http` URLs.
///
/// Caps each await with [capped]. Throws an [HttpFetchException], which isn't
/// retried, if [url] is not an `https` URL, or for a redirect to another
/// scheme, an invalid or duplicate `Location` header, or too many redirects.
Future<HttpClientResponse> _fetchWithSecureRedirects(
  HttpClient client,
  Uri url,
  Duration Function(Duration limit) capped,
) async {
  _validateHttpsUrl(url, 'download from');
  var currentUrl = url;
  for (var redirects = 0; ; redirects++) {
    final request = await client
        .getUrl(currentUrl)
        .timeout(capped(defaultConnectionTimeout));
    request.followRedirects = false;
    final response = await request.close().timeout(
      capped(defaultConnectionTimeout),
    );
    // `headers[name]` instead of `headers.value(name)`, which throws an
    // `HttpException` (an `IOException`) on duplicate header lines.
    final locations = response.headers[HttpHeaders.locationHeader];
    if (!response.isRedirect || locations == null || locations.isEmpty) {
      return response;
    }
    await response.drain<void>().timeout(capped(defaultConnectionTimeout));
    if (locations.length > 1) {
      throw HttpFetchException(
        'Received multiple Location headers from $currentUrl while '
        'downloading from $url.',
      );
    }
    final location = locations.single;
    final Uri nextUrl;
    try {
      nextUrl = currentUrl.resolve(location);
    } on FormatException catch (e) {
      throw HttpFetchException(
        'Received invalid redirect location "$location" from $currentUrl '
        'while downloading from $url: $e',
      );
    }
    _validateHttpsUrl(
      nextUrl,
      'follow the redirect from $currentUrl to',
      originalUrl: url,
    );
    if (redirects == _maxRedirects) {
      throw HttpFetchException('Too many redirects downloading from $url.');
    }
    currentUrl = nextUrl;
  }
}

void _validateHttpsUrl(Uri target, String action, {Uri? originalUrl}) {
  final suffix = originalUrl == null
      ? ''
      : ', while downloading from $originalUrl';
  if (target.scheme != 'https') {
    throw HttpFetchException(
      'Refusing to $action $target, which is not an https URL$suffix.',
    );
  }
  if (target.host.isEmpty) {
    throw HttpFetchException(
      'Refusing to $action $target, which has no host$suffix.',
    );
  }
  if (target.hasPort && (target.port < 1 || target.port > 65535)) {
    throw HttpFetchException(
      'Refusing to $action $target, which has an invalid port '
      '(${target.port})$suffix.',
    );
  }
}

bool _isRetryableStatus(int statusCode, HttpHeaders headers) {
  if (statusCode == HttpStatus.requestTimeout ||
      statusCode == HttpStatus.tooManyRequests ||
      (statusCode >= 500 && statusCode < 600)) {
    return true;
  }
  if (statusCode == HttpStatus.forbidden) {
    // `headers[name]` instead of `headers.value(name)`, which throws an
    // `HttpException` (an `IOException`) on duplicate header lines.
    return (headers[HttpHeaders.retryAfterHeader]?.any(
              (v) => v.trim().isNotEmpty,
            ) ??
            false) ||
        (headers['x-ratelimit-remaining']?.any((v) => v.trim() == '0') ??
            false);
  }
  return false;
}

Duration? _parseRetryAfter(HttpHeaders headers, DateTime Function() now) {
  final raw = headers[HttpHeaders.retryAfterHeader]
      ?.map((v) => v.trim())
      .where((v) => v.isNotEmpty)
      .firstOrNull;
  if (raw == null) return null;
  if (_delaySecondsPattern.hasMatch(raw)) {
    // Clamp before constructing a Duration so huge values cannot overflow
    // 64-bit microseconds or fail `int.tryParse`.
    final seconds = int.tryParse(raw);
    if (seconds == null || seconds >= _maxRetryAfter.inSeconds) {
      return _maxRetryAfter;
    }
    return Duration(seconds: seconds);
  }
  try {
    return _clampRetryAfter(HttpDate.parse(raw).difference(now()));
  } on FormatException {
    return null;
  } on HttpException {
    return null;
  }
}

Duration _exponentialBackoff(int attempt) {
  // `Duration(seconds: s)` overflows 64-bit microseconds once `s >= 2^44`.
  // Capping at 2^40 seconds avoids overflow while still exceeding any
  // realistic `totalTimeout`.
  final shift = attempt - 1;
  return Duration(seconds: 1 << (shift > 40 ? 40 : shift));
}

Duration _clampRetryAfter(Duration duration) {
  if (duration <= Duration.zero) return Duration.zero;
  return duration > _maxRetryAfter ? _maxRetryAfter : duration;
}

Duration _minDuration(Duration a, Duration b) => a <= b ? a : b;

/// Exception thrown by [fetchHttpWithRetry] when a request fails permanently
/// (for example, a non-`https` URL or redirect, an invalid or duplicate
/// `Location` header, or too many redirects) or when all retry attempts or the
/// overall deadline are exhausted.
final class HttpFetchException implements Exception {
  final String message;

  const HttpFetchException(this.message);

  @override
  String toString() => message;
}

final class _RetryableDownloadFailure implements Exception {
  final String message;
  final String summary;
  final Duration? retryAfter;

  const _RetryableDownloadFailure({
    required this.message,
    required this.summary,
    this.retryAfter,
  });
}
