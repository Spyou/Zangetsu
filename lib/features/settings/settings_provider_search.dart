import 'package:flutter/foundation.dart';

typedef SettingsProviderField = ({String id, String title});
typedef SettingsProviderTarget = ({
  String sourceId,
  String repoUrl,
  String title,
  List<SettingsProviderField> fields,
});

/// Reflects schemas already opened by the user. No provider is started merely
/// to search Settings, and no field values are stored here.
abstract final class SettingsProviderSearch {
  static final targets = ValueNotifier<List<SettingsProviderTarget>>(const []);

  static void remember(SettingsProviderTarget target) {
    targets.value = [
      ...targets.value.where(
        (item) =>
            item.sourceId != target.sourceId || item.repoUrl != target.repoUrl,
      ),
      target,
    ];
  }

  static String anchor(String field) => 'provider-field-$field';
}
