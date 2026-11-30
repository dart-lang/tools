## 2.3.0-wip

* Rewrite internal modification logic to use a lossless Concrete Syntax Tree
  (CST) and slot-directed mutations, with debug-mode checks verifying edit slot
  bounds, layout/formatting preservation, and comment conservation.
* Preserve comments written above a removed entry in flow collections (matching
  block collection removal behavior).
* Allow `YamlEditor.update` to replace alias references (`*alias`), subtrees
  containing alias references (but no referenced anchors), and sibling entries
  in collections that contain aliases or anchors, while still throwing
  `AliasException` when traversing through an alias/referenced anchor or
  overwriting a referenced anchor.
* Indent literal (`|`) and folded (`>`) block-scalar bodies in block mappings
  by 2 spaces past the mapping key column instead of 4.
* Require Dart `^3.4.0` and `package:yaml` `^3.2.0`.
* Fix `YamlEditor.appendToList` and map updates when adding to flow collections
  with a trailing comma.

## 2.2.4

-  Removes comments associated with a node when `remove` is called.
    - `v2.2.3` and earlier.
      ```yaml
      ## Before edit
      ---
      key: value # These
            # dangling
              # should be
                # removed.

      # Safe
      next:
        - value # These
                # should be
                # removed.

        # Safe
        - next
      ```

      ```yaml
      # After edit:
      #   1. YamlEditor.remove(['key'])
      #   2. YamlEditor.remove(['next', 0])
      ---
            # dangling
              # should be
                # removed.

      # Ignored
      next:
                # should be
                # removed.

        # Safe
        - next
      ```

    - `v2.2.4` and later (same string as above)

      ```yaml
      # After edit:
      #   1. YamlEditor.remove(['key'])
      #   2. YamlEditor.remove(['next', 0])
      ---
      # Ignored
      next:
        # Safe
        - next
      ```

## 2.2.3

- Fix alphabetical ordering when inserting into a single-element maps.
  ([#2258](https://github.com/dart-lang/tools/issues/2258))

## 2.2.2

- Suppress warnings previously printed to `stdout` when parsing YAML internally.
- Fix error thrown when inserting duplicate keys to different maps in the same
  list.
  ([#69](https://github.com/dart-lang/yaml_edit/issues/69))

- Fix error thrown when inserting in nested list using `spliceList` method
  ([#83](https://github.com/dart-lang/yaml_edit/issues/83))

- Fix error thrown when string has spaces when applying `ScalarStyle.FOLDED`.
  ([#41](https://github.com/dart-lang/yaml_edit/issues/41)). Resolves
  ([[#86](https://github.com/dart-lang/yaml_edit/issues/86)]).

- Require Dart 3.1

- Move to `dart-lang/tools` monorepo.

## 2.2.1

- Require Dart 3.0
- Fix removal of last key in blockmap when key has no value
  ([#55](https://github.com/dart-lang/yaml_edit/issues/55)).

## 2.2.0

- Fix inconsistent line endings when inserting maps into a document using `\r\n`.
  ([#65](https://github.com/dart-lang/yaml_edit/issues/65))

- `AliasError` is changed to `AliasException` and exposed in the public API.

  All node-mutating methods on `YamlEditor`, i.e. `update()`, `appendToList()`,
  `prependToList()`, `insertIntoList()`, `spliceList()`, `remove()` will now
  throw an exception instead of an error when encountering an alias on the path
  to modify.

  This allows catching and handling when this is happening.

## 2.1.1

- Require Dart 2.19

## 2.1.0

- **Breaking** `wrapAsYamlNode(value, collectionStyle, scalarStyle)` will apply
  `collectionStyle` and `scalarStyle` recursively when wrapping a children of
  `Map` and `List`.
  While this may change the style of the YAML documents written by applications
  that rely on the old behavior, such YAML documents should still be valid.
  Hence, we hope it is reasonable to make this change in a minor release.
- Fix for cases that can't be encoded correctly with
  `scalarStyle: ScalarStyle.SINGLE_QUOTED`.
- Fix YamlEditor `appendToList` and `insertIntoList` functions inserts new item into next yaml item
  rather than at end of list.
  ([#23](https://github.com/dart-lang/yaml_edit/issues/23))

## 2.0.3

- Updated the value of the pubspec `repository` field.

## 2.0.2

- Fix trailing whitespace after adding new key with block-value to map
  ([#15](https://github.com/dart-lang/yaml_edit/issues/15)).
- Updated `repository` and other meta-data in `pubspec.yaml`.

## 2.0.1

- License changed to BSD, as this package is now maintained by the Dart team.
- Fixed minor lints.

## 2.0.0

- Migrated to null-safety.
- API will no-longer return `null` in-place of a `YamlNode`, instead a
  `YamlNode` with `YamlNode.value == null` should be used. These are easily
  created with `wrapAsYamlNode(null)`.

## 1.0.3

- Fixed bug in adding an empty map as a map value.

## 1.0.2

- Throws an error if the final YAML after edit is not parsable.
- Fixed bug in adding to empty map values, when it is followed by other content.

## 1.0.1

- Updated behavior surrounding list and map removal.
- Fixed bug in dealing with empty values.

## 1.0.0

- Initial release.
