import 'package:flutter/material.dart';

import '../../core/di/injector.dart';
import '../../core/profiles/profile_sources.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_text.dart';

/// Appended to a repo row's detail line when the source is already installed on
/// this device for another profile: Install just turns it on, with no download.
const String kOnDeviceTag = 'On this device';

/// Shown while the active profile is on the main profile's sources: it can look
/// at them, but adding, removing and switching them off belong to the main
/// profile.
class LockedSourcesBanner extends StatelessWidget {
  const LockedSourcesBanner({super.key});

  @override
  Widget build(BuildContext context) {
    if (!sl.isRegistered<ProfileSources>()) return const SizedBox.shrink();
    final sources = sl<ProfileSources>();
    return ValueListenableBuilder<int>(
      valueListenable: sources.revision,
      builder: (context, _, _) {
        if (!sources.isLocked || sources.bannerDismissed) {
          return const SizedBox.shrink();
        }
        return Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: AppColors.surface2,
              borderRadius: BorderRadius.circular(14),
            ),
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Row(
                children: [
                  Icon(
                    Icons.lock_outline_rounded,
                    color: AppColors.textSecondary,
                    size: 18,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      "This profile uses the main profile's sources. Turn off "
                      '"Use primary sources" in Edit profile to keep your own.',
                      style: AppText.caption.copyWith(
                        color: AppColors.textSecondary,
                      ),
                    ),
                  ),
                  // Close it; it comes back if the switch is turned off and on.
                  IconButton(
                    tooltip: 'Hide',
                    visualDensity: VisualDensity.compact,
                    onPressed: sources.dismissBanner,
                    icon: Icon(
                      Icons.close_rounded,
                      color: AppColors.textSecondary,
                      size: 18,
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
