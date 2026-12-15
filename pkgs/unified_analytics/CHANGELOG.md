## 8.5.0-wip

- Added `Event.lintUsage`, which reports many enabled lints in one event (as
  comma-separated `lints_N` parameters, with `name:count` when a lint is
  enabled in more than one options file, and an optional `source` for lint-set
  provenance) instead of one `Event.lintUsageCount` event per lint, and
  `Event.lintUsageEvents` to split a map of lint counts into as few `lintUsage`
  events as possible.
- Added a `fallbackRootTool` parameter to `getEnvironment()` so callers can
  pass a root tool to fall back on (for example the IDE that spawned the
  process) instead of setting `DASH__TOOL` themselves.
- `LogHandler.logFileStats` no longer reads the log file into memory when it
  exceeds `kMaxLogFileSize`, and discards any `FileSystemException` thrown
  while reading it, to avoid crashing or exhausting memory on an abnormally
  large or corrupted log file. Such a file is also deleted and replaced with an
  empty one, so that it doesn't keep stats from being collected.
- Added a required `analysisReason` parameter to the `analysisStatistics`
  constructor to report the reason for re-creating the analysis context
  collection and hence re-analyzing the IDE workspace.
- Added a `diagnosticReportedCount` constructor to create a new kind of event
  used to report how often a diagnostic with a given code has been reported.
- Added `Event.migrateRun` and `Event.migrateRound` to track `dart migrate`
  requests and their SDK version steps, with an explicit parameter for each
  field.
- Removed `Event.migrateEvent` and `DashEvent.migrateEvent`. Use
  `Event.migrateRun` and `Event.migrateRound` instead.
- Added optional `targetPackage`, `targetPackageVersion`, and
  `targetPackageConstraint` parameters to the `Event.dartCliCommandExecuted`
  constructor to report the public package resolved by standalone commands
  such as `dart install <package>` and `dart run <package>@<version>`.

## 8.4.0

- Added `DashToolKind` and `DashTool.kind` to distinguish top-level tools from
  shared components, plus `DashTool.canBeRootTool`.
- Added shared-component `DashTool` values: `analysisServer`
  (`analysis-server`), `dartMcpServer` (`dart-mcp-server`), and `skillsCli`
  (`skills-cli`).
- `topLevelTool()` now ignores a `DASH__TOOL` value that names a shared
  component and falls back to the current tool.
- Deprecated `topLevelTool()`. Tools no longer need to read `DASH__TOOL`
  themselves: pass your own tool to `Analytics`, which resolves the root tool,
  and use `getEnvironment()` for child processes.
- `Analytics` now resolves the root tool (the user's entry point) from
  `DASH__TOOL`, then an optional new `fallbackRootTool` parameter on
  `Analytics` and `Analytics.development`, then the tool itself. Only tools,
  never shared components, can be the root tool.
- Every event now carries two new user properties: `root_tool`, the resolved
  root tool, and `leaf_tool`, the logical tool passed as `tool` to `Analytics`
  (a top-level tool or a shared component).
- The `tool` user property keeps its current value, the tool itself for a
  top-level tool and the root tool for a shared component, so existing
  dashboards keep working. It's deprecated and will be removed in a future
  release.
- `LogFileStats.toolCount` now counts events by leaf tool, falling back to
  `tool` for log records written before `leaf_tool` existed.
- Added `fallbackRootTool` and `rootTool` (a test-only override) parameters to
  `Analytics.fake`, which resolves `DASH__TOOL` from its `environment`.
- Opt-in status, the first-run and consent-message-version checks,
  `clientShowedMessage()`, and `getConsentMessage` are now keyed on the root
  tool instead of the tool. A shared component never shows its own consent
  message or gets its own line in the config file.
- If no root tool resolves, which can only happen for a shared component,
  analytics are disabled for the session, in internal builds too: the
  `Analytics` factories return a `NoOpAnalytics`, and other instances report
  `okToSend == false`, show no consent message, and never write to the config
  file.
- Fixed `getEnvironment()` to set `DASH__TOOL` to the tool's label (for
  example `vscode-plugins`) instead of its Dart enum name (`vscodePlugins`),
  which `DashTool.fromLabel` rejected. It now passes on the resolved root
  tool, so a shared component never passes on itself, and leaves out
  `DASH__TOOL` when no root tool resolves.

## 8.3.0

- Exported `areAnalyticsSuppressedIn`, which reads `DASH__SUPPRESS_ANALYTICS`
  from a provided environment map instead of the real process environment.
  This lets tools with an overridable environment (such as `dartdev`) let
  `DASH__SUPPRESS_ANALYTICS` take precedence over their own implicit
  suppression, e.g.
  `areAnalyticsSuppressedIn(environment, defaultValue: isBot)`.

## 8.2.0

- Default `agent` in `Analytics` and `Analytics.development` to
  `AiAgent.detectAgentName(Platform.environment)` when omitted.
- Tightened `AiAgent.cursor` detection in `AiAgent.detectAgentName` to check
  `CURSOR_AGENT` and `CURSOR_EXTENSION_HOST_ROLE=agent-exec` rather than
  `TERM_PROGRAM=cursor` or any `CURSOR_*` environment variable.
- Added `Analytics.isBot` to detect CI and bot environments from environment
  variables.

## 8.1.0

- Added optional `isExternal` parameter to `Analytics.fake` to allow overriding
  the build configuration during testing.
- Dropped dependency on `package:platform` in favor of `dart:io`.
- Made sending an event append to the log file instead of reading it and,
  once full, rewriting it; the log is now trimmed only when it passes 4 MiB.
  This cuts the synchronous cost of `send` with a full log from about 16 ms
  to under 1 ms.
- `Analytics` instances no longer send any events, including from
  `setTelemetry`, when `DASH__SUPPRESS_ANALYTICS` is `true`.
- Added optional `environment` parameter to `Analytics.fake`; it defaults to
  empty, so tests ignore `DASH__SUPPRESS_ANALYTICS` in the real environment.
- Added `Event.migrateEvent` to track events from `dart migrate`.

## 8.0.18

- Added optional `hostArch` parameter to `Event.flutterCommandResult`.
- Added optional `pubspecHasFlutterSdk`, `pubspecEnvironmentSdk`, and
  `pubspecDependencies` parameters to the `Event.dartCliCommandExecuted`
  constructor.
- Dependencies are deterministically sorted and chunked using a hash-based
  algorithm salted with the canonical dependency set to fit within Google
  Analytics 4 parameter limitations without alphabetical or global package bias.
- Add optional `minSdkConstraints` and `languageVersionOverrides` parameters
  to the `Event.contextStructure` constructor.
- Add `isExternal` to indicate if analytics are collected from an extenal build
  system. The analytics consent mechanism is bypassed for non external builds.

## 8.0.17
- Added optional `agentPlugin` parameter to the `Event.dartMCPEvent` constructor to identify
agent plugin usage.

## 8.0.16
- Added `Event.packageSkillsEvent` to track events from package:skills.

## 8.0.15
- Added IDE and plugin information to `Event.serverSession`.
- Discard any `Exception` or `Error` thrown while reading or writing analytics logs.
- Added `agent` parameter to `Analytics` constructors to track the AI coding assistant/agent executing the tool.

## 8.0.14
- Added HCPP related analytics to `Event.commandUsageValues`.

## 8.0.13
- Added `DashEnvVar` utilities for environment variable handling.

## 8.0.12
- Require Dart 3.10
- Added `success` indicator and `label` to `Event.flutterTrackAndroidDependencies`

## 8.0.11
- Added `Event.flutterTrackAndroidDependencies` to track android dependencies.
- Deprecated `Event.flutterWasmDryRun` in favor of `Event.flutterWasmDryRunPackage`.
- Added `Event.plugins` to track new analyzer plugins
- Added `DashEvent.ideEvent` to track IDE reported events.

## 8.0.10
- Added `Event.flutterWasmDryRunPackage` to track dart2wasm dry run metrics from Flutter
  including public package information.

## 8.0.9
- Added `libraryDiagnosticsBundleFailures` to `Event.analysisStatistics`.

## 8.0.8
- More data for `Event.analysisStatistics` for events from Dart Analysis Server.

## 8.0.7
- Added optional fields `contextWorkspaceType` and `numberOfPackagesInWorkspace`
  to `Event.contextStructure` for workspace and packages distribution from the
  Dart Analysis Server.
- Removed `Event.contextStructure` optional fields `contextsFromBothFiles`,
  `contextsFromOptionsFiles`,`contextsFromPackagesFiles`,`contextsWithoutFiles`.

## 8.0.6
- Added `Event.analysisStatistics` for events from Dart Analysis Server, about analysis.

## 8.0.5
- Fix `Event.flutterWasmDryRun` fields.

## 8.0.4
- Changed `Event.flutterWasmDryRun` to track dart2wasm dry run metrics from Flutter.

## 8.0.3
- Changed `Event.contextStructure` to make optional data that's no longer being
  collected and to add data about the size of library cycles.

## 8.0.2
- Added `Event.dartMCPEvent` for events from the `dart mcp-server` command.

## 8.0.1
- Added `Event.flutterInjectDarwinPlugins` event for plugins injected into an iOS/macOS project.

## 8.0.0
- Send `enabled_features` as an event parameter in all events rather than as a user property.

## 7.0.2
- Allow `LogStatsFile` to contain more granular event types (specifically `property_editor` events).

## 7.0.1
- Fixed `UnsupportedError` thrown when Event.exception is called without providing a value for `args`.

## 7.0.0
- Added a required parameter `screen` to the `Event.devtoolsEvent` constructor.
- Added an optional parameter `additionalMetrics` to the `Event.devtoolsEvent` constructor.
- Added `CustomMetrics` class for unified_analytics clients to define custom event metrics.
- Removed parameters `uiDurationMicros`, `rasterDurationMicros`, `shaderCompilationDurationMicros`,
`traceEventCount`, `cpuSampleCount`, `cpuStackDepth`, `heapDiffObjectsBefore`, `heapDiffObjectsAfter`,
`heapObjectsTotal`, `rootSetCount`, `rowCount`, `inspectorTreeControllerId`, `androidAppId`, `iosBundleId`
from the `Event.devtoolsEvent` constructor.

## 6.1.5
- Remove any `data` entries with a null value in the `Event.exception` constructor.

## 6.1.4

- Fix formatting and remove dependency on `package:intl`.
- Remove direct usage of `package:path` in favor of `package:file`.
- Added `androidAppId` and `iosBundleId` to the `Event.devtoolsEvent` constructor.

## 6.1.3

- Require Dart 3.4.
- Added `isWasm` parameter to the `Event.devtoolsEvent` constructor.
- Added an optional parameter `data` to the `Event.exception` constructor.

## 6.1.2

- Avoid opening large telemetry log files to prevent out of memory errors.

## 6.1.1

- Fixed bug where calling `Analytics.send` could result in a `FileSystemException` when unable to write to a log file.

## 6.1.0

- Added new event constructor `Event.devtoolsEvent` for the single devtools event with a new enum value `DashEvent.devtoolsEvent`

## 6.0.0

- Consolidate `Session` functionality into `UserProperty` to prevent race condition crash where session logic crashed before initializing `UserProperty`
- Get rid of `late` variables throughout implementation class, `AnalyticsImpl`
- Any error events (`Event.analyticsException`) encountered within package will be sent when invoking `Analytics.close`; replacing `ErrorHandler` functionality
- Exposing new method for `FakeAnalytics.sendPendingErrorEvents` to send error events on command
- Added `Event.fromJson` static method to generate instance of `Event` from JSON
- Remove unused parameters `measurementId` and `apiSecret` from the `Analytics.test` constructor
- Remove `Analytics.test` factory constructor in favor of `Analytics.fake` static method to return a `FakeAnalytics` instance
- Remove `FakeAnalytics` default constructor in favor of `Analytics.fake`

## 5.8.8

- [Bug fix](https://github.com/dart-lang/tools/issues/252) rewrite the other call site for the session file

## 5.8.7

- [Bug fix](https://github.com/dart-lang/tools/issues/252) to rewrite the `last_ping` key into the session json file

## 5.8.6

- Refactored session handler class to use the last modified timestamp as the last ping value to prevent writing to file with each send
- Bumping intl package to 0.19.0 to fix version solving issue with flutter_tools

## 5.8.5

- Fix late initialization error for `Analytics.userProperty` [bug](https://github.com/dart-lang/tools/issues/238)

## 5.8.4

- Exporting all enums from [`enums.dart`](https://github.com/dart-lang/tools/blob/main/pkgs/unified_analytics/lib/src/enums.dart) through `lib/testing.dart`

## 5.8.3

- [Fix bug](https://github.com/flutter/flutter/issues/143792) when parsing session json file

## 5.8.2

- Added new event `Event.analyticsException` to track internal errors for this package
- Redirecting the `Analytics.test` factory to return an instance of `FakeAnalytics`
- Exposing new helper function that can be used to parse the Dart SDK version

## 5.8.1

- Refactor logic for `okToSend` and `shouldShowMessage`
- Check devtools config file for legacy opt out status

## 5.8.0

- Fix template string for consent message
- Add `enabledFeatures` to constructor to collect features enabled for each dash tool

## 5.7.0

- Added the `Event.commandUsageValues` constructor

## 5.6.0

- Added the `Event.timing` constructor

## 5.5.0

- Edit to the `Event.flutterCommandResult` constructor to add `commandHasTerminal`
- Added timeout for `Analytics.setTelemetry` to prevent the clients from hanging
- Added the `Event.appleUsageEvent` constructor
- Added the `Event.exception` constructor

## 5.4.0

- Added the `Event.codeSizeAnalysis` constructor

## 5.3.0

- User property "host_os_version" added to provide detail version information about the host
- User property "locale" added to provide language related information
- User property "client_ide" (optional) added to provide the IDE used by the Dash tool using this package, if applicable
- Added the `Event.flutterCommandResult` constructor

## 5.2.0

- Added the `Event.hotRunnerInfo` constructor

## 5.1.0

- Added the `Event.flutterBuildInfo` constructor

## 5.0.0

- Update to the latest version of `package:dart_flutter_team_lints`
- Using internal futures list to store send events
- Added the `Event.doctorValidatorResult` constructor

## 4.0.1

- Adding constant for the NoOpAnalytics instance client ID to enable clients to reference it in tests

## 4.0.0

- Enhanced `LogFileStats` data to include information about flutter channel counts and tool counts
- Added new method to suppress telemetry collection temporarily for current invocation via `analytics.suppressTelemetry()`
- Added `SurveyHandler` feature to `Analytics` instance to fetch available surveys from remote endpoint to display to users along with functionality to dismiss them
- Surveys will be disabled for any users that have been opted out
- Shipping `FakeAnalytics` for clients of this tool that need to ensure workflows are sending events in tests
- Adding getter to `Analytics` instance to fetch the client ID being sent to GA4

## 3.0.0

- Allow latest package versions for `file` and `http`
- Introducing new `Event` class that will standardize what event data can be sent with each event
- Deprecating the `sendEvent` method in favor of the `send` method

## 2.0.0

- Refactoring `dateStamp` utility function to be defined in `utils.dart` instead of having static methods in `Initializer` and `ConfigHandler`
- Remove the `pddFlag` now that the revisions to the PDD have been finalized to persist data in the log file and session json file
- Opting out will now delete the contents of the CLIENT ID, session json, and log files; opting back in will regenerate them as events send
- `enableAsserts` parameter added to constructors for `Analytics` to check body of POST request for Google Analytics 4 limitations
- Now checking if write permissions are enabled for user's home directory, if not allowed, `NoOpAnalytics` returned by `Analytics` factory constructor

## 1.1.0

- Added a `okToSend` getter so that clients can easily and accurately check the state of the consent mechanism.
- Initialize the config file with user opted out if user was opted out in legacy Flutter and Dart analytics

## 1.0.1

- Error handling on the `analytics.sendEvent(...)` method to silently error out and return a `500` http status code to let tools using this package know Google Analytics did not receive the event (all successful requests will have a status code of `2xx` provided by Google Analytics)

## 1.0.0

- Error handling functionality added to prevent malformed session json data from causing a crash
- Creating a new analytics constructor to point to a test instance of Google Analytics for developers
- Align supported tool list with PDD
- Exposing a new instance method that will need to be invoked when a client has successfully shown the consent message to the user `clientShowedMessage()`
- Adding and incrementing a tool's version will automatically use the current consent message version instead of incrementing by 1
- Default constructor has disabled the usage of local log file and session json file until revisions have landed to the privacy document

## 0.1.2

- Implemented fake Google Analytics Client for `Analytics.test(...)` constructor; marked with visible for testing annotation

## 0.1.1

- Bumping intl package to 0.18.0 to fix version solving issue with flutter_tools
- LogFileStats includes more information about how many events are persisted and total count of how many times each event was sent

## 0.1.0

- Initial version
