import 'package:flutter/material.dart';

import '../../core/app_mode.dart';
import '../../core/di/injector.dart';
import '../../core/nuvio/nuvio_manager.dart';
import '../../core/tv/tv_adapt.dart';
import '../../l10n/l10n.dart';

class NuvioSettingsSheet extends StatefulWidget {
  const NuvioSettingsSheet({
    super.key,
    required this.manager,
    required this.scraper,
    required this.fields,
  });

  final NuvioManager manager;
  final NuvioScraper scraper;
  final List<Map<String, dynamic>> fields;

  @override
  State<NuvioSettingsSheet> createState() => _NuvioSettingsSheetState();
}

class _NuvioSettingsSheetState extends State<NuvioSettingsSheet> {
  final _form = GlobalKey<FormState>();
  late final _values = widget.manager.settingsOf(widget.scraper.uid);
  bool _saving = false;
  bool _failed = false;

  bool get _isTv => sl.isRegistered<AppMode>() && sl<AppMode>().isTv;

  /// The TV text box has no form version, so its text is kept here.
  final _tvText = <String, TextEditingController>{};

  @override
  void dispose() {
    for (final controller in _tvText.values) {
      controller.dispose();
    }
    super.dispose();
  }

  /// [field] with the TV text box, keeping its validation and saving.
  Widget _tvFormField(
    String key,
    TextFormField field,
    InputDecoration decoration,
    Object? type,
  ) {
    final secret = type == 'password';
    final controller = _tvText.putIfAbsent(
      key,
      () => TextEditingController(text: field.initialValue),
    );
    return FormField<String>(
      validator: (_) => field.validator?.call(controller.text),
      onSaved: (_) => field.onSaved?.call(controller.text),
      builder: (state) => tvTextField(
        TextField(
          controller: controller,
          decoration: decoration.copyWith(errorText: state.errorText),
          enabled: !_saving,
          obscureText: secret,
          autocorrect: !secret,
          enableSuggestions: !secret,
          keyboardType: type == 'number'
              ? const TextInputType.numberWithOptions(
                  decimal: true,
                  signed: true,
                )
              : null,
        ),
      ),
    );
  }

  Future<void> _save() async {
    final form = _form.currentState!;
    if (!form.validate()) return;
    form.save();
    setState(() {
      _saving = true;
      _failed = false;
    });
    try {
      await widget.manager.saveSettings(widget.scraper.uid, _values);
      if (mounted) Navigator.pop(context);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _failed = true;
      });
    }
  }

  Object? _value(Map<String, dynamic> field, String key) =>
      _values[key] ?? field['default'];

  Widget _field(Map<String, dynamic> field) {
    final type = field['type'];
    final key = field['key'];
    final Object? label = field['label'];
    final title = label is String
        ? label
        : key is String
        ? key
        : '';
    if (type == 'info') return Text(title);
    if (key is! String || key.isEmpty) return const SizedBox.shrink();
    final initial = _value(field, key);
    final decoration = InputDecoration(labelText: title);
    switch (type) {
      case 'toggle':
        return SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(title),
          value: initial == true,
          onChanged: _saving
              ? null
              : (value) => setState(() => _values[key] = value),
        );
      case 'select':
        final options = <Object, String>{};
        final raw = field['options'];
        if (raw is List) {
          for (final option in raw.whereType<Map>()) {
            final value = option['value'];
            if (value is! String && value is! num && value is! bool) continue;
            final label = option['label'];
            options[value as Object] = label is String
                ? label
                : value.toString();
          }
        }
        return DropdownButtonFormField<Object>(
          initialValue: options.containsKey(initial) ? initial : null,
          decoration: decoration,
          isExpanded: true,
          items: [
            for (final entry in options.entries)
              DropdownMenuItem(value: entry.key, child: Text(entry.value)),
          ],
          onChanged: _saving ? null : (value) => _values[key] = value,
        );
      case 'text':
      case 'password':
      case 'number':
        final numeric = type == 'number';
        final formField = TextFormField(
          initialValue: initial is String || initial is num ? '$initial' : '',
          decoration: decoration,
          enabled: !_saving,
          obscureText: type == 'password',
          autocorrect: type != 'password',
          enableSuggestions: type != 'password',
          keyboardType: numeric
              ? const TextInputType.numberWithOptions(
                  decimal: true,
                  signed: true,
                )
              : null,
          validator: numeric
              ? (value) {
                  final text = value?.trim() ?? '';
                  return text.isEmpty || num.tryParse(text)?.isFinite == true
                      ? null
                      : context.l10n.nuvioInvalidNumber;
                }
              : null,
          onSaved: (value) {
            if (numeric) {
              final number = num.tryParse(value?.trim() ?? '');
              if (number == null) {
                _values.remove(key);
              } else {
                _values[key] = number;
              }
            } else {
              _values[key] = value ?? '';
            }
          },
        );
        return _isTv
            ? _tvFormField(key, formField, decoration, type)
            : formField;
      default:
        return const SizedBox.shrink();
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.scraper.name),
    content: SizedBox(
      width: 440,
      child: SingleChildScrollView(
        child: Form(
          key: _form,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final field in widget.fields)
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: _field(field),
                ),
              if (_failed) Text(context.l10n.nuvioActionFailed),
            ],
          ),
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: _saving ? null : () => Navigator.of(context).pop(),
        child: Text(context.l10n.cancel),
      ),
      FilledButton(
        onPressed: _saving ? null : _save,
        child: Text(context.l10n.save),
      ),
    ],
  );
}
