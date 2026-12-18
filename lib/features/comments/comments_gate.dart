import 'package:flutter/material.dart';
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

class _UsernameBody extends StatefulWidget {
  const _UsernameBody({required this.cubit, required this.current});
  final CommentsAccountCubit cubit;
  final CommentsMe? current;
  @override
  State<_UsernameBody> createState() => _UsernameBodyState();
}

class _UsernameBodyState extends State<_UsernameBody> {
  late final _c = TextEditingController(text: widget.current?.username ?? '');
  String? _error;
  bool _busy = false;

  bool get _locked =>
      widget.current?.usernameChangeAvailableAt?.isAfter(DateTime.now()) ??
      false;

  bool get _canSave =>
      !_busy &&
      !_locked &&
      _c.text.trim().isNotEmpty &&
      _c.text.trim() != widget.current?.username;

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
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

  @override
  Widget build(BuildContext context) {
    final current = widget.current;
    final remaining = current?.usernameChangesRemaining;
    final String? changeDetails;
    if (_locked) {
      final available = MaterialLocalizations.of(
        context,
      ).formatFullDate(current!.usernameChangeAvailableAt!.toLocal());
      changeDetails = 'You can change your username again on $available.';
    } else if (current?.username == null || remaining == null) {
      changeDetails = null;
    } else if (remaining > 0) {
      changeDetails = remaining == 1
          ? '1 immediate change left. After that, you can change it every 14 days.'
          : '$remaining immediate changes left. After that, you can change it every 14 days.';
    } else {
      changeDetails =
          'You can change it now. Your next change will be available in 14 days.';
    }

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
        if (changeDetails != null) ...[
          Text(changeDetails, style: AppText.body),
          const SizedBox(height: 12),
        ],
        TextField(
          controller: _c,
          enabled: !_locked && !_busy,
          autofocus: !_locked,
          maxLength: 20,
          autocorrect: false,
          enableSuggestions: false,
          decoration: InputDecoration(
            hintText: 'username',
            errorText: _error,
            prefixText: '@',
          ),
          onChanged: (_) => setState(() => _error = null),
          onSubmitted: (_) => _save(),
        ),
        const SizedBox(height: 8),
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
