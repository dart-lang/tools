// Copyright (c) 2014, the Dart project authors.
// Copyright (c) 2006, Kirill Simonov.
//
// Use of this source code is governed by an MIT-style
// license that can be found in the LICENSE file or at
// https://opensource.org/licenses/MIT.

import 'dart:collection';

import 'package:collection/collection.dart';

import 'yaml_node.dart';
import 'yaml_node_wrapper.dart';

/// A [Map] that compares its keys based on [deepEquals].
Map<K, V> deepEqualsMap<K, V>() =>
    LinkedHashMap(equals: deepEquals, hashCode: deepHashCode);

/// Pair of values with pairwise identity equality.
///
/// Cannot use `(Object?, Object?)` since that has undefined identity.
final class _IdPair {
  final Object? value1;
  final Object? value2;
  _IdPair(this.value1, this.value2);

  @override
  bool operator ==(Object other) =>
      other is _IdPair &&
      identical(value1, other.value1) &&
      identical(value2, other.value2);

  @override
  int get hashCode =>
      Object.hash(identityHashCode(value1), identityHashCode(value2));
}

/// Whether two objects are structurally equivalent.
///
/// Considers two NaN values to be equivalent, handles self-referential
/// structures, and considers [YamlScalar]s to be equal to their values.
bool deepEquals(Object? obj1, Object? obj2) => _DeepEquals().equals(obj1, obj2);

/// Iterative structural equality checker with cycle detection and pair caching.
class _DeepEquals {
  final _parents1 = Map<Object?, int>.identity();
  final _parents2 = Map<Object?, int>.identity();

  /// Pairs of containers already proven structurally equivalent in this
  /// comparison, avoiding repeated traversal of shared DAG subgraphs.
  final _seen = HashSet<_IdPair>();

  /// Explicit stack of active comparison frames replacing Dart call-stack
  /// recursion.
  ///
  /// Each frame holds the in-progress traversal state for a nested container
  /// comparison (a [List] or [Map] pair) or a hash-collision key match. The
  /// top frame ([List.last]) is the currently executing work item.
  final _frames = <_EqualsFrame>[];

  /// Number of active [_MapKeyMatchFrame]s on [_frames].
  ///
  /// While non-zero, container comparisons may be speculative and are not
  /// cached in [_seen] upon completion.
  int _keyMatchDepth = 0;

  /// Whether [root1] and [root2] are structurally equivalent.
  bool equals(Object? root1, Object? root2) {
    if (identical(root1, root2)) return true;
    if (!_pushOrCompare(root1, root2)) return false;

    while (_frames.isNotEmpty) {
      if (!_step(_frames.last) && !_unwindToNextCandidate()) return false;
    }

    return true;
  }

  /// Advances the top comparison [frame] by one unit of work (a list element,
  /// map entry, or hash-collision key candidate).
  ///
  /// May mutate [frame] in place, push a child frame onto [_frames] (recording
  /// its containers in [_parents1] and [_parents2]), or pop [frame] once all
  /// of its work is complete. Returns `false` if this step discovers a
  /// mismatch, or `true` if the step matched or queued child comparisons.
  bool _step(_EqualsFrame frame) => switch (frame) {
        final _ListEqualsFrame frame => _stepList(frame),
        final _SingleEntryMapEqualsFrame frame => _stepSingleEntryMap(frame),
        final _MapEqualsFrame frame => _stepMap(frame),
        final _MapKeyMatchFrame frame => _stepMapKeyMatch(frame),
      };

  bool _stepList(_ListEqualsFrame frame) {
    if (frame.index >= frame.list1.length) {
      _popParentFrame(frame.list1, frame.list2, matched: true);
      return true;
    }
    final i = frame.index++;
    return _pushOrCompare(frame.list1[i], frame.list2[i]);
  }

  bool _stepSingleEntryMap(_SingleEntryMapEqualsFrame frame) {
    switch (frame.stage++) {
      case 0:
        return _pushOrCompare(frame.key1, frame.key2);
      case 1:
        return _pushOrCompare(frame.value1, frame.value2);
      default:
        _popParentFrame(frame.map1, frame.map2, matched: true);
        return true;
    }
  }

  bool _stepMap(_MapEqualsFrame frame) {
    if (frame.pendingValues case (final v1, final v2)) {
      frame.pendingValues = null;
      return _pushOrCompare(v1, v2);
    }
    if (!frame.entries1.moveNext()) {
      _popParentFrame(frame.map1, frame.map2, matched: true);
      return true;
    }
    final e1 = frame.entries1.current;
    final bucket = frame.buckets[deepHashCode(e1.key)];
    if (bucket == null || bucket.isEmpty) return false;
    if (bucket.length == 1) {
      final e2 = bucket.removeLast();
      frame.pendingValues = (e1.value, e2.value);
      return _pushOrCompare(e1.key, e2.key);
    }
    _keyMatchDepth++;
    _frames.add(_MapKeyMatchFrame(e1.key, e1.value, bucket));
    return true;
  }

  bool _stepMapKeyMatch(_MapKeyMatchFrame frame) {
    if (frame.tryingKey) {
      final matched = frame.bucket.removeAt(frame.candidateIndex);
      _frames.removeLast();
      _keyMatchDepth--;
      return _pushOrCompare(frame.value1, matched.value);
    }
    if (frame.candidateIndex < frame.bucket.length) {
      frame.tryingKey = true;
      return _pushOrCompare(
        frame.key1,
        frame.bucket[frame.candidateIndex].key,
      );
    }
    _frames.removeLast();
    _keyMatchDepth--;
    return false;
  }

  /// Compares [obj1] and [obj2] immediately for scalars, or pushes a container
  /// comparison frame onto [_frames] for non-empty [List] and [Map] pairs.
  ///
  /// Returns `false` when the two values are known not to be equal without
  /// further traversal, and `true` if they are equal or have been queued for
  /// structural comparison.
  bool _pushOrCompare(Object? obj1, Object? obj2) {
    if (obj1 is YamlScalar) obj1 = obj1.value;
    if (obj2 is YamlScalar) obj2 = obj2.value;

    if (obj1 is List && obj2 is List) return _pushList(obj1, obj2);
    if (obj1 is Map && obj2 is Map) return _pushMap(obj1, obj2);
    if (obj1 is num && obj2 is num) {
      return (obj1.isNaN && obj2.isNaN) || obj1 == obj2;
    }
    return obj1 == obj2;
  }

  bool _pushList(List<Object?> list1, List<Object?> list2) {
    final index1 = _parents1[list1];
    final index2 = _parents2[list2];
    if (index1 != null || index2 != null) return index1 == index2;
    if (list1.length != list2.length) return false;
    if (list1.isEmpty) return true;
    if (_seen.contains(_IdPair(list1, list2))) return true;
    final depth = _parents1.length;
    _parents1[list1] = depth;
    _parents2[list2] = depth;
    _frames.add(_ListEqualsFrame(list1, list2));
    return true;
  }

  bool _pushMap(Map<Object?, Object?> map1, Map<Object?, Object?> map2) {
    final index1 = _parents1[map1];
    final index2 = _parents2[map2];
    if (index1 != null || index2 != null) return index1 == index2;
    if (map1.length != map2.length) return false;
    if (map1.isEmpty) return true;
    if (_seen.contains(_IdPair(map1, map2))) return true;
    final depth = _parents1.length;
    _parents1[map1] = depth;
    _parents2[map2] = depth;
    if (map1.length == 1) {
      final e1 = _mapEntries(map1).first;
      final e2 = _mapEntries(map2).first;
      _frames.add(
        _SingleEntryMapEqualsFrame(
          map1,
          map2,
          e1.key,
          e1.value,
          e2.key,
          e2.value,
        ),
      );
    } else {
      _frames.add(_MapEqualsFrame(map1, map2));
    }
    return true;
  }

  void _popParentFrame(Object obj1, Object obj2, {required bool matched}) {
    _frames.removeLast();
    _parents1.remove(obj1);
    _parents2.remove(obj2);
    if (matched && _keyMatchDepth == 0) {
      _seen.add(_IdPair(obj1, obj2));
    }
  }

  /// Unwinds [_frames] after a mismatch, popping active parent frames until a
  /// [_MapKeyMatchFrame] is reached so the next hash-colliding key candidate
  /// can be tried.
  ///
  /// Returns `true` if a backtracking candidate frame was found and advanced,
  /// or `false` if the entire comparison has failed.
  bool _unwindToNextCandidate() {
    while (_frames.isNotEmpty) {
      final frame = _frames.last;
      switch (frame) {
        case _ListEqualsFrame():
          _popParentFrame(frame.list1, frame.list2, matched: false);
        case _SingleEntryMapEqualsFrame():
          _popParentFrame(frame.map1, frame.map2, matched: false);
        case _MapEqualsFrame():
          _popParentFrame(frame.map1, frame.map2, matched: false);
        case _MapKeyMatchFrame():
          frame.tryingKey = false;
          frame.candidateIndex++;
          return true;
      }
    }
    return false;
  }
}

sealed class _EqualsFrame {}

final class _ListEqualsFrame extends _EqualsFrame {
  final List<Object?> list1;
  final List<Object?> list2;
  int index = 0;

  _ListEqualsFrame(this.list1, this.list2);
}

final class _SingleEntryMapEqualsFrame extends _EqualsFrame {
  final Map<Object?, Object?> map1;
  final Map<Object?, Object?> map2;
  final Object? key1;
  final Object? value1;
  final Object? key2;
  final Object? value2;
  int stage = 0;

  _SingleEntryMapEqualsFrame(
    this.map1,
    this.map2,
    this.key1,
    this.value1,
    this.key2,
    this.value2,
  );
}

/// Frame for comparing two multi-entry maps without calling `map2.containsKey`.
///
/// Calling `containsKey` on a [YamlMap] re-enters `deepEquals` via the backing
/// `LinkedHashMap`, which would cause unbounded Dart call-stack recursion on
/// nested map keys. Instead, entries from [map2] are bucketed by
/// [deepHashCode] so key and value comparisons stay on [_DeepEquals._frames].
final class _MapEqualsFrame extends _EqualsFrame {
  final Map<Object?, Object?> map1;
  final Map<Object?, Object?> map2;
  final Iterator<MapEntry<Object?, Object?>> entries1;

  /// Unmatched entries from [map2], grouped by `deepHashCode(entry.key)`.
  final Map<int, List<MapEntry<Object?, Object?>>> buckets;

  /// Value pair `(v1, v2)` waiting to be compared once the current single-entry
  /// bucket's key comparison succeeds, or `null` when ready for the next entry.
  (Object?, Object?)? pendingValues;

  _MapEqualsFrame(this.map1, this.map2)
      : entries1 = _mapEntries(map1).iterator,
        buckets = _buildBuckets(map2);

  static Map<int, List<MapEntry<Object?, Object?>>> _buildBuckets(
    Map<Object?, Object?> map,
  ) {
    final buckets = <int, List<MapEntry<Object?, Object?>>>{};
    for (final entry in _mapEntries(map)) {
      (buckets[deepHashCode(entry.key)] ??= []).add(entry);
    }
    return buckets;
  }
}

/// Frame for resolving a hash-colliding key lookup against [bucket].
///
/// Assumes entries in [bucket] have pairwise non-[deepEquals] keys (as holds
/// for [YamlMap]s): once a candidate key matches [key1], that entry is removed
/// and value comparison does not backtrack to remaining candidates.
final class _MapKeyMatchFrame extends _EqualsFrame {
  final Object? key1;
  final Object? value1;
  final List<MapEntry<Object?, Object?>> bucket;
  int candidateIndex = 0;
  bool tryingKey = false;

  _MapKeyMatchFrame(this.key1, this.value1, this.bucket);
}

/// A hash code for [obj] such that structurally equivalent objects
/// will have the same hash code.
///
/// This supports deep equality for maps and lists, including those with
/// self-referential structures, and returns the same hash code for
/// [YamlScalar]s and their values.
int deepHashCode(Object? obj) => _DeepHashCode().hash(obj);

/// Iterative structural hash code calculator with cycle detection and caching.
class _DeepHashCode {
  /// Cached hashes for containers already visited, used both for cycle
  /// detection and to avoid repeated traversal of shared DAG subgraphs.
  final _seen = Map<Object, int>.identity();

  /// Explicit stack of active hashing frames replacing Dart call-stack
  /// recursion.
  ///
  /// Each frame holds the in-progress traversal state and accumulated child
  /// hashes for a nested [Map] or [Iterable]. The top frame ([List.last]) is
  /// the currently executing work item.
  final _frames = <_HashFrame>[];

  /// A structural hash code for [root].
  int hash(Object? root) {
    var result = _pushOrHash(root);
    while (_frames.isNotEmpty) {
      result = _step(_frames.last, result);
    }
    return result!;
  }

  /// Advances the top hashing [frame] by one unit of work, incorporating
  /// [childHash] if the previous step produced a completed child hash.
  ///
  /// May mutate [frame] in place, push a child frame onto [_frames] (recording
  /// its container in [_seen]), or pop [frame] once all of its children are
  /// hashed. Returns the completed hash when a scalar or finished container
  /// resolves immediately, or `null` when a child container frame was pushed.
  int? _step(_HashFrame frame, int? childHash) => switch (frame) {
        final _MapHashFrame frame => _stepMap(frame, childHash),
        final _IterableHashFrame frame => _stepIterable(frame, childHash),
      };

  int? _stepMap(_MapHashFrame frame, int? childHash) {
    if (childHash != null) {
      if (!frame.hashingValue) {
        frame.keyHashes.add(childHash);
        frame.hashingValue = true;
        return _pushOrHash(frame.entries.current.value);
      }
      frame.valueHashes.add(childHash);
      frame.hashingValue = false;
    }
    if (frame.entries.moveNext()) {
      return _pushOrHash(frame.entries.current.key);
    }
    _frames.removeLast();
    const equality = UnorderedIterableEquality<Object?>();
    return _seen[frame.value] = Object.hash(
      equality.hash(frame.keyHashes),
      equality.hash(frame.valueHashes),
    );
  }

  int? _stepIterable(_IterableHashFrame frame, int? childHash) {
    if (childHash != null) {
      frame.elementHashes.add(childHash);
    }
    if (frame.elements.moveNext()) {
      return _pushOrHash(frame.elements.current);
    }
    _frames.removeLast();
    return _seen[frame.value] =
        const IterableEquality<Object?>().hash(frame.elementHashes);
  }

  /// Hashes [value] immediately for scalars and already-seen containers, or
  /// pushes a container hashing frame onto [_frames] for [Map] and [Iterable]
  /// values.
  ///
  /// Returns the hash code when [value] resolves without further traversal, or
  /// `null` when a child frame has been queued on [_frames].
  int? _pushOrHash(Object? value) {
    if (value is YamlScalar) value = value.value;
    if (value is Map) {
      final cachedHash = _seen[value];
      if (cachedHash != null) return cachedHash;
      _seen[value] = _seen.length;
      _frames.add(_MapHashFrame(value));
      return null;
    }
    if (value is Iterable) {
      final cachedHash = _seen[value];
      if (cachedHash != null) return cachedHash;
      _seen[value] = _seen.length;
      _frames.add(_IterableHashFrame(value));
      return null;
    }
    return value.hashCode;
  }
}

sealed class _HashFrame {}

final class _MapHashFrame extends _HashFrame {
  final Map<Object?, Object?> value;
  final Iterator<MapEntry<Object?, Object?>> entries;
  final keyHashes = <int>[];
  final valueHashes = <int>[];
  bool hashingValue = false;

  _MapHashFrame(this.value) : entries = _mapEntries(value).iterator;
}

final class _IterableHashFrame extends _HashFrame {
  final Iterable<Object?> value;
  final Iterator<Object?> elements;
  final elementHashes = <int>[];

  _IterableHashFrame(this.value) : elements = value.iterator;
}

Iterable<MapEntry<Object?, Object?>> _mapEntries(Map<Object?, Object?> map) =>
    map is YamlMap && map is! YamlMapWrapper ? map.nodes.entries : map.entries;
