import 'dart:io';
import 'dart:typed_data';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:dio/dio.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import '../../core/ui/floating_glass_header.dart';
import '../../core/ui/settings_widgets.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:image_picker/image_picker.dart';

import '../../core/app_mode.dart';
import '../../core/di/injector.dart';
import '../../core/profiles/profile_avatar_uploader.dart';
import '../../core/profiles/viewer_profile.dart';
import '../../core/profiles/viewer_profile_avatar.dart';
import '../../core/supabase/supabase_service.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_text.dart';
import '../../core/ui/buttons.dart';
import '../../core/tv/tv_adapt.dart';
import '../../core/tv/tv_focusable.dart';
import 'auth_cubit.dart';
import 'auth_screens_tv.dart';
import 'pair_tv_screen.dart';
import 'reconnect.dart';
import '../../l10n/l10n.dart';
import '../../l10n/ui_strings.dart';

/// Returns true if logged in. Otherwise shows a "Sign in to {action}" snackbar
/// with a Sign-in action and returns false — the gate for My List / history.
bool requireLogin(BuildContext context, {String? action}) {
  if (context.read<AuthCubit>().state.isLoggedIn) return true;
  final act = action ?? context.l10n.signInToUseThis;
  ScaffoldMessenger.of(context)
    ..clearSnackBars()
    ..showSnackBar(
      SnackBar(
        backgroundColor: AppColors.surface2,
        behavior: SnackBarBehavior.floating,
        content: Text(
          context.l10n.signInToAction(act),
          style: AppText.body.copyWith(color: Colors.white),
        ),
        action: SnackBarAction(
          label: context.l10n.signIn,
          textColor: AppColors.accent,
          onPressed: () => Navigator.of(
            context,
          ).push(MaterialPageRoute(builder: (_) => const LoginScreen())),
        ),
      ),
    );
  return false;
}

// ─────────────────────────────────────────────────────────────────────────────
// Shared dark text field
// ─────────────────────────────────────────────────────────────────────────────

class _Field extends StatelessWidget {
  const _Field({
    required this.controller,
    required this.hint,
    this.icon,
    this.obscure = false,
    this.keyboard,
  });
  final TextEditingController controller;
  final String hint;
  final IconData? icon;
  final bool obscure;
  final TextInputType? keyboard;

  @override
  Widget build(BuildContext context) {
    return TextField(
      controller: controller,
      obscureText: obscure,
      keyboardType: keyboard,
      style: AppText.body.copyWith(color: AppColors.textPrimary),
      decoration: InputDecoration(
        hintText: hint,
        hintStyle: AppText.body.copyWith(color: AppColors.textTertiary),
        prefixIcon: icon == null
            ? null
            : Icon(icon, color: AppColors.textTertiary, size: 20),
        filled: true,
        fillColor: AppColors.surface,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 16,
          vertical: 16,
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: const BorderSide(color: AppColors.hairline, width: 0.5),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(color: AppColors.accent, width: 1),
        ),
      ),
    );
  }
}

/// "Forgot password?" for every sign-in screen: asks for the account email
/// (prefilled with [email]) and sends a Supabase reset link. Works signed out.
Future<void> showForgotPasswordDialog(
  BuildContext context, {
  String email = '',
}) async {
  final controller = TextEditingController(text: email);
  final target = await showDialog<String>(
    context: context,
    builder: (dctx) => AlertDialog(
      title: Text(context.l10n.resetPassword),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Text(
            "Enter your account email and we'll send a link to set a new "
            'password.',
          ),
          const SizedBox(height: 16),
          TextField(
            controller: controller,
            autofocus: true,
            keyboardType: TextInputType.emailAddress,
            decoration: InputDecoration(
              labelText: context.l10n.email,
              hintText: context.l10n.youExampleCom,
            ),
            onSubmitted: (v) => Navigator.of(dctx).pop(v.trim()),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(dctx).pop(),
          child: Text(context.l10n.cancel),
        ),
        FilledButton(
          onPressed: () => Navigator.of(dctx).pop(controller.text.trim()),
          child: Text(context.l10n.sendLink),
        ),
      ],
    ),
  );
  controller.dispose();
  if (target == null || target.isEmpty || !context.mounted) return;
  final err = await sl<AuthCubit>().sendRecovery(target);
  if (!context.mounted) return;
  ScaffoldMessenger.of(
    context,
  ).showSnackBar(SnackBar(content: Text(err ?? context.l10n.resetLinkSent)));
}

// ─────────────────────────────────────────────────────────────────────────────
// Login
// ─────────────────────────────────────────────────────────────────────────────

class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key});
  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final _email = TextEditingController();
  final _password = TextEditingController();

  @override
  void dispose() {
    _email.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _submit(BuildContext context) async {
    final ok = await context.read<AuthCubit>().login(
      _email.text.trim(),
      _password.text,
    );
    if (ok && context.mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    if (sl<AppMode>().isTv) return const LoginScreenTv();
    return _AuthScaffold(
      title: context.l10n.welcomeBack,
      subtitle: context.l10n.signInToSyncYourListAcrossDevices,
      children: [
        _Field(
          controller: _email,
          hint: context.l10n.email,
          icon: Icons.mail_outline,
          keyboard: TextInputType.emailAddress,
        ),
        const SizedBox(height: 12),
        _Field(
          controller: _password,
          hint: context.l10n.password,
          icon: Icons.lock_outline,
          obscure: true,
        ),
        Align(
          alignment: AlignmentDirectional.centerEnd,
          child: TextButton(
            onPressed: () =>
                showForgotPasswordDialog(context, email: _email.text.trim()),
            child: Text(context.l10n.forgotPassword),
          ),
        ),
        const SizedBox(height: 8),
        BlocBuilder<AuthCubit, AuthState>(
          builder: (context, state) => _SubmitBlock(
            label: context.l10n.logIn,
            busy: state.busy,
            error: localizeAuthError(context.l10n, state.error),
            onPressed: () => _submit(context),
          ),
        ),
        const SizedBox(height: 14),
        _SwitchLink(
          prompt: context.l10n.dontHaveAnAccount,
          action: context.l10n.signUp,
          onTap: () => Navigator.of(context).pushReplacement(
            MaterialPageRoute(builder: (_) => const SignupScreen()),
          ),
        ),
      ],
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Signup
// ─────────────────────────────────────────────────────────────────────────────

class SignupScreen extends StatefulWidget {
  const SignupScreen({super.key});
  @override
  State<SignupScreen> createState() => _SignupScreenState();
}

class _SignupScreenState extends State<SignupScreen> {
  final _name = TextEditingController();
  final _email = TextEditingController();
  final _password = TextEditingController();

  /// Photo picked before the account exists. Uploaded right after signUp
  /// succeeds (the avatars bucket needs an authenticated session, which only
  /// exists once the account + session are created).
  String? _avatarPath;

  @override
  void dispose() {
    _name.dispose();
    _email.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _pickAvatar() async {
    final x = await ImagePicker().pickImage(
      source: ImageSource.gallery,
      // Avatars render at ~40–96px, so 256px is still 2–3× the display size —
      // keeps the Appwrite bucket tiny (~15–30 KB/pic) with no visible quality loss.
      maxWidth: 256,
      maxHeight: 256,
      imageQuality: 80,
    );
    if (x != null && mounted) setState(() => _avatarPath = x.path);
  }

  Future<void> _submit(BuildContext context) async {
    if (_password.text.length < 8) {
      ScaffoldMessenger.of(context)
        ..clearSnackBars()
        ..showSnackBar(
          SnackBar(
            content: Text(context.l10n.passwordMustBeAtLeast8Characters),
          ),
        );
      return;
    }
    final auth = context.read<AuthCubit>();
    final ok = await auth.signUp(
      _name.text.trim(),
      _email.text.trim(),
      _password.text,
    );
    if (!ok) return; // error already surfaced via state
    // Session is live now — upload the chosen photo before leaving.
    if (_avatarPath != null) await auth.updateAvatar(_avatarPath!);
    if (context.mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    if (sl<AppMode>().isTv) return const SignupScreenTv();
    return _AuthScaffold(
      title: context.l10n.createAccount,
      subtitle: context.l10n.saveYourListAndContinueWatchingAnywhere,
      children: [
        Center(
          child: _AvatarPicker(path: _avatarPath, onTap: _pickAvatar),
        ),
        const SizedBox(height: 24),
        _Field(
          controller: _name,
          hint: context.l10n.name,
          icon: Icons.person_outline,
        ),
        const SizedBox(height: 12),
        _Field(
          controller: _email,
          hint: context.l10n.email,
          icon: Icons.mail_outline,
          keyboard: TextInputType.emailAddress,
        ),
        const SizedBox(height: 12),
        _Field(
          controller: _password,
          hint: context.l10n.password8Characters,
          icon: Icons.lock_outline,
          obscure: true,
        ),
        const SizedBox(height: 20),
        BlocBuilder<AuthCubit, AuthState>(
          builder: (context, state) => _SubmitBlock(
            label: context.l10n.createAccount,
            busy: state.busy,
            error: localizeAuthError(context.l10n, state.error),
            onPressed: () => _submit(context),
          ),
        ),
        const SizedBox(height: 14),
        _SwitchLink(
          prompt: 'Already have an account?',
          action: context.l10n.logIn,
          onTap: () => Navigator.of(context).pushReplacement(
            MaterialPageRoute(builder: (_) => const LoginScreen()),
          ),
        ),
      ],
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Profile (logged-in)
// ─────────────────────────────────────────────────────────────────────────────

class ProfileAccountSection extends StatefulWidget {
  const ProfileAccountSection({super.key});

  @override
  State<ProfileAccountSection> createState() => _ProfileAccountSectionState();
}

class _ProfileAccountSectionState extends State<ProfileAccountSection> {
  bool _avatarUploading = false;

  Future<void> _pickAvatar(BuildContext context) async {
    final pickGif = await showModalBottomSheet<bool>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.photo_outlined),
              title: const Text('Photo from gallery'),
              onTap: () => Navigator.of(context).pop(false),
            ),
            ListTile(
              leading: const Icon(Icons.movie_filter_outlined),
              title: const Text('Animated GIF file'),
              onTap: () => Navigator.of(context).pop(true),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (pickGif == null || !mounted) return;

    late final Uint8List bytes;
    if (pickGif) {
      try {
        final file = await FilePicker.pickFile(
          type: FileType.custom,
          allowedExtensions: const ['gif'],
        );
        if (file == null || !mounted) return;
        if (await file.length() > ProfileAvatarUploader.maxGifSourceBytes) {
          if (context.mounted) {
            ScaffoldMessenger.maybeOf(context)?.showSnackBar(
              const SnackBar(
                content: Text(
                  'This GIF is too large to optimize safely. Try a smaller file.',
                ),
              ),
            );
          }
          return;
        }
        if (!mounted) return;
        bytes = await file.readAsBytes();
      } catch (_) {
        if (context.mounted) {
          ScaffoldMessenger.maybeOf(context)?.showSnackBar(
            const SnackBar(content: Text('Could not read that GIF file.')),
          );
        }
        return;
      }
    } else {
      final x = await ImagePicker().pickImage(
        source: ImageSource.gallery,
        maxWidth: ProfileAvatarUploader.maxAvatarDimension.toDouble(),
        maxHeight: ProfileAvatarUploader.maxAvatarDimension.toDouble(),
        imageQuality: 100,
      );
      if (x == null || !context.mounted) return;
      bytes = await x.readAsBytes();
    }

    if (!context.mounted) return;
    await _uploadAccountAvatar(context, bytes);
  }

  Future<void> _uploadAccountAvatar(
    BuildContext context,
    Uint8List bytes,
  ) async {
    if (!context.mounted) return;
    final profiles = sl<ViewerProfileStore>();
    final profile = profiles.profiles.firstWhere(
      (profile) => profile.id == kDefaultProfileId,
    );
    final token = sl<SupabaseService>().client.auth.currentSession?.accessToken;
    if (token == null) {
      ScaffoldMessenger.maybeOf(
        context,
      )?.showSnackBar(SnackBar(content: Text(context.l10n.couldntUpdatePhoto)));
      return;
    }

    setState(() => _avatarUploading = true);
    final uploader = ProfileAvatarUploader(sl<Dio>());
    String? uploadedUrl;
    var savedLocally = false;
    try {
      uploadedUrl = await uploader.upload(bytes: bytes, token: token);
      if (uploadedUrl == null) throw StateError('Avatar upload failed');

      final synced = await profiles.update(
        profile.id,
        photoUrl: uploadedUrl,
        clearPhotoUrl: false,
      );
      savedLocally = profiles.profiles.any(
        (item) => item.id == profile.id && item.photoUrl == uploadedUrl,
      );
      if (!savedLocally) throw StateError('Profile photo was not saved');

      if (synced &&
          profile.photoUrl != null &&
          profile.photoUrl != uploadedUrl &&
          !profiles.profiles.any(
            (other) =>
                other.id != profile.id && other.photoUrl == profile.photoUrl,
          )) {
        await uploader.delete(url: profile.photoUrl!, token: token);
      }
    } catch (_) {
      if (uploadedUrl != null && !savedLocally) {
        await uploader.delete(url: uploadedUrl, token: token);
      }
      if (context.mounted) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          SnackBar(content: Text(context.l10n.couldntUpdatePhoto)),
        );
      }
    } finally {
      if (mounted) setState(() => _avatarUploading = false);
    }
  }

  /// Keep the sign-in account name and default viewer-profile name in sync.
  Future<void> _editName(BuildContext context, String current) async {
    final ctrl = TextEditingController(text: current);
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(context.l10n.editName),
        content: tvTextField(
          TextField(
            controller: ctrl,
            autofocus: true,
            textCapitalization: TextCapitalization.words,
            textInputAction: TextInputAction.done,
            maxLength: 40,
            decoration: InputDecoration(hintText: context.l10n.yourName),
            onSubmitted: (v) => Navigator.pop(ctx, v.trim()),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(context.l10n.cancel),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
            child: Text(context.l10n.save),
          ),
        ],
      ),
    );
    if (name == null || name.isEmpty || !context.mounted) {
      return;
    }
    final auth = context.read<AuthCubit>();
    final profiles = sl<ViewerProfileStore>();
    final defaultProfile = profiles.profiles.firstWhere(
      (profile) => profile.id == kDefaultProfileId,
    );
    final updateAccount = auth.state.displayName != name;
    final updateProfile = defaultProfile.name != name;
    if (!updateAccount && !updateProfile) return;

    final messenger = ScaffoldMessenger.of(context);
    final oldAccountName = auth.state.displayName;
    if (updateAccount && !await auth.updateName(name)) {
      if (!context.mounted) return;
      messenger.showSnackBar(
        SnackBar(content: Text(context.l10n.couldnTUpdateYourName)),
      );
      return;
    }
    if (!updateProfile || await profiles.rename(defaultProfile.id, name)) {
      return;
    }

    final profileRestored = await profiles.rename(
      defaultProfile.id,
      defaultProfile.name,
    );
    final accountRestored =
        !updateAccount || await auth.updateName(oldAccountName);
    if (context.mounted) {
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            profileRestored && accountRestored
                ? context.l10n.couldnTUpdateYourName
                : 'Could not restore both names. Check your connection.',
          ),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) => BlocBuilder<AuthCubit, AuthState>(
    builder: (context, state) {
      final isTv = sl.isRegistered<AppMode>() && sl<AppMode>().isTv;
      if (!state.isLoggedIn) {
        void signIn() {
          Navigator.of(
            context,
          ).push(MaterialPageRoute(builder: (_) => const LoginScreen()));
        }

        return Padding(
          padding: EdgeInsets.fromLTRB(24, isTv ? 20 : 28, 24, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(context.l10n.notSignedIn),
              const SizedBox(height: 12),
              if (isTv)
                TvFocusable(
                  autofocus: true,
                  semanticLabel: context.l10n.signIn,
                  onTap: signIn,
                  variant: TvFocusVariant.row,
                  borderRadius: 14,
                  child: Container(
                    height: 56,
                    decoration: BoxDecoration(
                      color: const Color(0x1AFFFFFF),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: AppColors.hairline, width: 0.5),
                    ),
                    child: Center(
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(
                            Icons.login_rounded,
                            color: AppColors.textPrimary,
                            size: 20,
                          ),
                          const SizedBox(width: 8),
                          Text(
                            context.l10n.signIn,
                            style: AppText.button.copyWith(
                              color: AppColors.textPrimary,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                )
              else
                SecondaryButton(
                  label: context.l10n.signIn,
                  icon: Icons.login_rounded,
                  onPressed: signIn,
                ),
            ],
          ),
        );
      }

      Widget accountAvatar() {
        final radius = isTv ? 56.0 : 48.0;
        final profiles = sl.isRegistered<ViewerProfileStore>()
            ? sl<ViewerProfileStore>()
            : null;
        Widget buildAvatar(String? accountPhotoUrl) => CircleAvatar(
          radius: radius,
          backgroundColor: AppColors.surface2,
          backgroundImage: accountPhotoUrl != null
              ? CachedNetworkImageProvider(accountPhotoUrl)
              : null,
          child: accountPhotoUrl == null
              ? Text(
                  state.displayName.isNotEmpty
                      ? state.displayName[0].toUpperCase()
                      : '?',
                  style: AppText.largeTitle,
                )
              : null,
        );
        if (profiles == null) return buildAvatar(state.avatarUrl);
        return ValueListenableBuilder<int>(
          valueListenable: profiles.revision,
          builder: (context, _, _) {
            final defaultProfile = profiles.profiles.firstWhere(
              (profile) => profile.id == kDefaultProfileId,
            );
            return buildAvatar(
              profilePhotoForFace(
                profile: defaultProfile,
                accountPhotoUrl: state.avatarUrl,
              ),
            );
          },
        );
      }

      final avatar = accountAvatar();
      final avatarBusy = state.busy || _avatarUploading;
      final name = Text(state.displayName, style: AppText.title);
      final logout = isTv
          ? TvFocusable(
              onTap: () async {
                final done = await safeLogout(context);
                if (done && context.mounted) Navigator.of(context).pop();
              },
              child: SizedBox(
                height: 56,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: const Color(0x1AFFFFFF),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: AppColors.hairline, width: 0.5),
                  ),
                  child: Center(
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(
                          Icons.logout_rounded,
                          color: AppColors.textPrimary,
                          size: 20,
                        ),
                        const SizedBox(width: 8),
                        Text(
                          context.l10n.logOut,
                          style: AppText.button.copyWith(
                            color: AppColors.textPrimary,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            )
          : SecondaryButton(
              label: context.l10n.logOut,
              icon: Icons.logout_rounded,
              onPressed: () async {
                // Backs up an un-synced library first / warns before wiping.
                final done = await safeLogout(context);
                if (done && context.mounted) Navigator.of(context).pop();
              },
            );

      return Padding(
        padding: EdgeInsets.fromLTRB(24, isTv ? 20 : 28, 24, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Center(
              child: isTv
                  ? avatar
                  : GestureDetector(
                      onTap: avatarBusy ? null : () => _pickAvatar(context),
                      child: Stack(
                        alignment: AlignmentDirectional.bottomEnd,
                        children: [
                          avatar,
                          Container(
                            padding: const EdgeInsets.all(6),
                            decoration: BoxDecoration(
                              color: AppColors.accent,
                              shape: BoxShape.circle,
                            ),
                            child: avatarBusy
                                ? const SizedBox(
                                    width: 14,
                                    height: 14,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: Colors.white,
                                    ),
                                  )
                                : const Icon(
                                    Icons.camera_alt_rounded,
                                    size: 14,
                                    color: Colors.white,
                                  ),
                          ),
                        ],
                      ),
                    ),
            ),
            const SizedBox(height: 16),
            Center(
              child: isTv
                  ? name
                  : InkWell(
                      borderRadius: BorderRadius.circular(8),
                      onTap: () => _editName(context, state.displayName),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 4,
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Flexible(
                              child: Text(
                                state.displayName,
                                style: AppText.title,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            const SizedBox(width: 7),
                            const Icon(
                              Icons.edit_rounded,
                              size: 15,
                              color: AppColors.textTertiary,
                            ),
                          ],
                        ),
                      ),
                    ),
            ),
            const SizedBox(height: 4),
            Center(
              child: Text(state.user?.email ?? '', style: AppText.caption),
            ),
            SizedBox(height: isTv ? 24 : 32),
            if (!isTv) ...[
              SizedBox(
                width: double.infinity,
                child: SecondaryButton(
                  label: context.l10n.pairATV,
                  icon: Icons.tv_rounded,
                  onPressed: () =>
                      Navigator.of(context).push(PairTvScreen.route()),
                ),
              ),
              const SizedBox(height: 12),
            ],
            SizedBox(width: double.infinity, child: logout),
          ],
        ),
      );
    },
  );
}

class ProfileScreen extends StatelessWidget {
  const ProfileScreen({super.key});

  @override
  Widget build(BuildContext context) {
    if (sl<AppMode>().isTv) return const ProfileScreenTv();
    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: floatingGlassPageAppBar(
        settingsAppBar(context.l10n.profile),
        keepBottom: false,
      ),
      body: ListView(children: const [ProfileAccountSection()]),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Shared bits
// ─────────────────────────────────────────────────────────────────────────────

/// Circular avatar picker for the signup form — shows the chosen image or a
/// placeholder with a camera badge + context.l10n.addPhoto caption.
class _AvatarPicker extends StatelessWidget {
  const _AvatarPicker({required this.path, required this.onTap});
  final String? path;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Stack(
            alignment: AlignmentDirectional.bottomEnd,
            children: [
              CircleAvatar(
                radius: 44,
                backgroundColor: AppColors.surface2,
                backgroundImage: path != null ? FileImage(File(path!)) : null,
                child: path == null
                    ? const Icon(
                        Icons.person_outline,
                        size: 40,
                        color: AppColors.textTertiary,
                      )
                    : null,
              ),
              Container(
                padding: const EdgeInsets.all(6),
                decoration: BoxDecoration(
                  color: AppColors.accent,
                  shape: BoxShape.circle,
                ),
                child: const Icon(
                  Icons.camera_alt_rounded,
                  size: 14,
                  color: Colors.white,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            path == null ? context.l10n.addPhoto : context.l10n.changePhoto,
            style: AppText.caption.copyWith(color: AppColors.textSecondary),
          ),
        ],
      ),
    );
  }
}

class _AuthScaffold extends StatelessWidget {
  const _AuthScaffold({
    required this.title,
    required this.subtitle,
    required this.children,
  });
  final String title;
  final String subtitle;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: floatingGlassPageAppBar(
        AppBar(backgroundColor: Colors.transparent),
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
          children: [
            Text(title, style: AppText.largeTitle),
            const SizedBox(height: 8),
            Text(subtitle, style: AppText.body),
            const SizedBox(height: 28),
            ...children,
          ],
        ),
      ),
    );
  }
}

class _SubmitBlock extends StatelessWidget {
  const _SubmitBlock({
    required this.label,
    required this.busy,
    required this.error,
    required this.onPressed,
  });
  final String label;
  final bool busy;
  final String? error;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (error != null) ...[
          Text(
            error!,
            style: AppText.caption.copyWith(color: AppColors.accent),
          ),
          const SizedBox(height: 10),
        ],
        SizedBox(
          height: 52,
          child: busy
              ? Center(
                  child: SizedBox(
                    width: 24,
                    height: 24,
                    child: CircularProgressIndicator(
                      strokeWidth: 2.4,
                      color: AppColors.accent,
                    ),
                  ),
                )
              : PrimaryButton(label: label, onPressed: onPressed),
        ),
      ],
    );
  }
}

class _SwitchLink extends StatelessWidget {
  const _SwitchLink({
    required this.prompt,
    required this.action,
    required this.onTap,
  });
  final String prompt;
  final String action;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: GestureDetector(
        onTap: onTap,
        behavior: HitTestBehavior.opaque,
        child: Text.rich(
          TextSpan(
            text: '$prompt ',
            style: AppText.caption,
            children: [
              TextSpan(
                text: action,
                style: AppText.caption.copyWith(
                  color: AppColors.accent,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
