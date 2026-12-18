import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/environment.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_text.dart';
import 'comments_cubit.dart';
import 'comments_models.dart';
import 'phone_comments_bridge.dart' show kCommentsTelegramBotName;

const kCommentsTelegramBot = kCommentsTelegramBotName;

Future<void> _sheet(BuildContext context, WidgetBuilder b) =>
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useRootNavigator: true,
      backgroundColor: AppColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (c) => Padding(
        padding: EdgeInsets.fromLTRB(
          20,
          20,
          20,
          20 + MediaQuery.viewInsetsOf(c).bottom,
        ),
        child: SafeArea(top: false, child: SingleChildScrollView(child: b(c))),
      ),
    );

Future<void> showVerifySheet(
  BuildContext context,
  CommentsAccountCubit cubit,
) => _sheet(context, (_) => _VerifyBody(cubit: cubit));

Future<void> showUsernameSheet(
  BuildContext context,
  CommentsAccountCubit cubit, {
  CommentsMe? current,
}) => _sheet(context, (_) => _UsernameBody(cubit: cubit, current: current));

/// [readOnly] is the plain guidelines (the ⓘ button): no "I agree" step.
Future<void> showRulesSheet(
  BuildContext context,
  CommentsAccountCubit cubit, {
  bool readOnly = false,
}) => _sheet(context, (_) => _RulesBody(cubit: cubit, readOnly: readOnly));

Widget _title(String t, String sub) => Column(
  crossAxisAlignment: CrossAxisAlignment.start,
  children: [
    Text(t, style: AppText.headline),
    const SizedBox(height: 6),
    Text(sub, style: AppText.body.copyWith(color: AppColors.textSecondary)),
    const SizedBox(height: 16),
  ],
);

class _VerifyBody extends StatefulWidget {
  const _VerifyBody({required this.cubit});
  final CommentsAccountCubit cubit;
  @override
  State<_VerifyBody> createState() => _VerifyBodyState();
}

class _VerifyBodyState extends State<_VerifyBody> {
  String? _error;
  bool _waiting = false;

  Future<void> _go(String provider) async {
    setState(() => _error = null);
    try {
      final code = await widget.cubit.startLink(provider);
      final url = provider == 'discord'
          ? '${Environment.vpsSyncUrl}/comments-verify/discord/start?code=$code'
          : 'https://t.me/$kCommentsTelegramBot?start=$code';
      await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
      if (!mounted) return;
      setState(() => _waiting = true);
      final ok = await widget.cubit.waitForVerified();
      if (!mounted) return;
      if (ok) {
        Navigator.of(context).pop();
      } else {
        setState(() {
          _waiting = false;
          _error = 'That link expired. Start again.';
        });
      }
    } on CommentsException catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      _title(
        'Verify to comment',
        'Link a Discord or Telegram account once. We only keep a private '
            'fingerprint of it, to stop ban evasion.',
      ),
      if (_waiting) ...[
        const Center(child: CircularProgressIndicator()),
        const SizedBox(height: 12),
        Center(
          child: Text(
            'Finish in Discord or Telegram, then come back.',
            style: AppText.caption.copyWith(color: AppColors.textSecondary),
          ),
        ),
      ] else ...[
        FilledButton.icon(
          onPressed: () => _go('discord'),
          icon: const Icon(Icons.forum_rounded),
          label: const Text('Verify with Discord'),
        ),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          onPressed: () => _go('telegram'),
          icon: const Icon(Icons.send_rounded),
          label: const Text('Verify with Telegram'),
        ),
      ],
      if (_error != null) ...[
        const SizedBox(height: 12),
        Text(_error!, style: AppText.caption.copyWith(color: AppColors.accent)),
      ],
    ],
  );
}

/// Why [name] can't be a username, or null if it can. Mirrors the server's
/// rule so a typo is caught without a round trip.
String? usernameProblem(String name) {
  if (!RegExp(r'^[A-Za-z0-9][A-Za-z0-9_.]{1,18}[A-Za-z0-9]$').hasMatch(name)) {
    return 'Use letters, numbers, _ or . and start and end with a letter or number.';
  }
  if (RegExp(r'[_.]{2}').hasMatch(name)) {
    return "Don't put _ or . twice in a row.";
  }
  return null;
}

class _UsernameBody extends StatefulWidget {
  const _UsernameBody({required this.cubit, this.current});
  final CommentsAccountCubit cubit;
  final CommentsMe? current;
  @override
  State<_UsernameBody> createState() => _UsernameBodyState();
}

enum _Check { idle, checking, free, taken, invalid, same, unknown }

class _UsernameBodyState extends State<_UsernameBody> {
  late final _c = TextEditingController(text: widget.current?.username ?? '');
  String? _error;
  bool _busy = false;
  _Check _check = _Check.same;
  String? _problem;
  List<String> _suggestions = const [];
  Timer? _debounce;
  int _token =
      0; // a slow answer for an old name must not overwrite a newer one

  bool get _locked =>
      widget.current?.usernameChangeAvailableAt?.isAfter(DateTime.now()) ??
      false;

  bool get _canSave =>
      !_busy && !_locked && (_check == _Check.free || _check == _Check.unknown);

  @override
  void initState() {
    super.initState();
    if (widget.current?.username == null) _check = _Check.idle;
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _c.dispose();
    super.dispose();
  }

  void _onChanged(String raw) {
    final name = raw.trim();
    _debounce?.cancel();
    final mine = widget.current?.username;
    _token++;
    setState(() {
      _error = null;
      _suggestions = const [];
      _problem = null;
      if (name.length < 3) {
        _check = _Check.idle;
      } else if (mine != null && name == mine) {
        _check = _Check.same;
      } else if ((_problem = usernameProblem(name)) != null) {
        _check = _Check.invalid;
      } else {
        _check = _Check.checking;
      }
    });
    if (_check != _Check.checking) return;
    final mine0 = _token;
    _debounce = Timer(const Duration(milliseconds: 450), () async {
      bool? free;
      try {
        free = await widget.cubit.usernameFree(name);
      } catch (_) {}
      if (!mounted || mine0 != _token) return;
      setState(
        () => _check = free == null
            ? _Check.unknown
            : free
            ? _Check.free
            : _Check.taken,
      );
      if (free == false) _suggest(name, mine0);
    });
  }

  /// A few free alternatives, so a taken name isn't a dead end.
  Future<void> _suggest(String name, int token) async {
    final room = name.length > 17 ? name.substring(0, 17) : name;
    final base = room.replaceAll(RegExp(r'[_.]+$'), '');
    final rnd = Random();
    final tries = {for (var i = 0; i < 5; i++) '$base${10 + rnd.nextInt(90)}'};
    final free = <String>[];
    await Future.wait(
      tries.map((t) async {
        try {
          if (await widget.cubit.usernameFree(t)) free.add(t);
        } catch (_) {}
      }),
    );
    if (!mounted || token != _token) return;
    setState(() => _suggestions = free.take(3).toList());
  }

  Future<void> _save() async {
    if (!_canSave) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.cubit.setUsername(_c.text.trim());
      if (mounted) Navigator.of(context).pop();
    } on CommentsException catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = e.message;
        });
      }
    }
  }

  Widget? _statusIcon() => switch (_check) {
    _Check.checking => const Padding(
      padding: EdgeInsets.all(12),
      child: SizedBox(
        width: 18,
        height: 18,
        child: CircularProgressIndicator(strokeWidth: 2),
      ),
    ),
    _Check.free => const Icon(
      Icons.check_circle_rounded,
      color: Color(0xFF4CAF50),
    ),
    _Check.taken || _Check.invalid => Icon(
      Icons.cancel_rounded,
      color: Theme.of(context).colorScheme.error,
    ),
    _ => null,
  };

  @override
  Widget build(BuildContext context) {
    final current = widget.current;
    final remaining = current?.usernameChangesRemaining;
    final name = _c.text.trim();
    final String changeDetails;
    if (_locked) {
      final available = MaterialLocalizations.of(
        context,
      ).formatFullDate(current!.usernameChangeAvailableAt!.toLocal());
      changeDetails = 'You can change your username again on $available.';
    } else if (current?.username == null || remaining == null) {
      changeDetails =
          'Choose carefully. After a few quick changes you can '
          'only change it every 14 days.';
    } else if (remaining > 0) {
      changeDetails = remaining == 1
          ? '1 immediate change left. After that, you can change it every 14 days.'
          : '$remaining immediate changes left. After that, you can change it every 14 days.';
    } else {
      changeDetails =
          'You can change it now. Your next change will be available in 14 days.';
    }

    final String? errorText =
        _error ??
        switch (_check) {
          _Check.taken => 'Someone already has @$name.',
          _Check.invalid => _problem,
          _ => null,
        };
    final String helper = switch (_check) {
      _Check.checking => 'Checking…',
      _Check.free => '@$name is free.',
      _Check.same => "That's your current username.",
      _Check.unknown => "Couldn't check right now. You can still try Save.",
      _ => '3 to 20 characters. Letters, numbers, _ and . only.',
    };

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _title(
          current?.username == null
              ? 'Pick a username'
              : 'Change comment username',
          'It appears on all your comments, including ones you already posted.',
        ),
        TextField(
          controller: _c,
          enabled: !_locked && !_busy,
          autofocus: !_locked,
          maxLength: 20,
          autocorrect: false,
          enableSuggestions: false,
          inputFormatters: [
            FilteringTextInputFormatter.allow(RegExp(r'[A-Za-z0-9_.]')),
          ],
          decoration: InputDecoration(
            hintText: 'username',
            prefixText: '@',
            errorText: errorText,
            errorMaxLines: 2,
            helperText: errorText == null ? helper : null,
            helperMaxLines: 2,
            helperStyle: _check == _Check.free
                ? const TextStyle(color: Color(0xFF4CAF50))
                : null,
            suffixIcon: _statusIcon(),
          ),
          onChanged: _onChanged,
          onSubmitted: (_) => _save(),
        ),
        if (_suggestions.isNotEmpty) ...[
          const SizedBox(height: 4),
          Text(
            'Try one of these',
            style: AppText.caption.copyWith(color: AppColors.textSecondary),
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 8,
            children: [
              for (final s in _suggestions)
                ActionChip(
                  label: Text('@$s'),
                  onPressed: () {
                    _c.value = TextEditingValue(
                      text: s,
                      selection: TextSelection.collapsed(offset: s.length),
                    );
                    _onChanged(s);
                  },
                ),
            ],
          ),
        ],
        const SizedBox(height: 12),
        Text(
          changeDetails,
          style: AppText.caption.copyWith(color: AppColors.textSecondary),
        ),
        const SizedBox(height: 16),
        FilledButton(
          onPressed: _canSave ? _save : null,
          child: Text(_busy ? 'Saving…' : 'Save'),
        ),
      ],
    );
  }
}

class _RulesBody extends StatefulWidget {
  const _RulesBody({required this.cubit, this.readOnly = false});
  final CommentsAccountCubit cubit;
  final bool readOnly;
  @override
  State<_RulesBody> createState() => _RulesBodyState();
}

class _RulesBodyState extends State<_RulesBody> {
  bool _busy = false;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      _title(
        widget.readOnly ? 'Comment guidelines' : 'Comment rules',
        'A few things to keep it friendly.',
      ),
      for (final r in const [
        'Be kind. No hate, harassment or threats.',
        'Mark spoilers with the toggle, or wrap them in ||like this||.',
        'No spam, ads or piracy links.',
        'Moderators can hide comments and pause accounts.',
      ])
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Text('•  $r', style: AppText.body),
        ),
      const SizedBox(height: 4),
      Text(
        'Comments are checked automatically by a safety service to catch abuse.',
        style: AppText.caption.copyWith(color: AppColors.textSecondary),
      ),
      if (!widget.readOnly) ...[
        const SizedBox(height: 8),
        FilledButton(
          onPressed: _busy
              ? null
              : () async {
                  setState(() => _busy = true);
                  try {
                    await widget.cubit.acceptRules();
                    if (context.mounted) Navigator.of(context).pop();
                  } on CommentsException {
                    if (mounted) setState(() => _busy = false);
                  }
                },
          child: const Text('I agree'),
        ),
      ],
    ],
  );
}
