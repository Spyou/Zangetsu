import 'dart:async';

import 'package:flutter/material.dart';

import '../../l10n/l10n.dart';
import 'network_status.dart';

/// A pill that slides in from the top when the connection really changes
/// ("No internet connection" / "Back online") and slides away on its own.
/// Never takes taps. Silent for the first answer after launch.
class NetworkBanner extends StatefulWidget {
  const NetworkBanner({super.key});

  @override
  State<NetworkBanner> createState() => _NetworkBannerState();
}

class _NetworkBannerState extends State<NetworkBanner> {
  bool? _was = NetworkStatus.online.value;
  bool _online = true;
  bool _shown = false;
  bool _used = false; // nothing to draw until the first flip
  Timer? _hide;

  @override
  void initState() {
    super.initState();
    NetworkStatus.online.addListener(_onChange);
  }

  @override
  void dispose() {
    _hide?.cancel();
    NetworkStatus.online.removeListener(_onChange);
    super.dispose();
  }

  void _onChange() {
    final now = NetworkStatus.online.value;
    final was = _was;
    _was = now;
    if (was == null || now == null || was == now) return;
    _hide?.cancel();
    _hide = Timer(const Duration(milliseconds: 2500), () {
      if (mounted) setState(() => _shown = false);
    });
    setState(() {
      _online = now;
      _shown = true;
      _used = true;
    });
  }

  @override
  Widget build(BuildContext context) {
    if (!_used) return const SizedBox.shrink();
    final l10n = context.l10n;
    return SafeArea(
      child: IgnorePointer(
        child: AnimatedSlide(
          offset: _shown ? Offset.zero : const Offset(0, -1.6),
          duration: const Duration(milliseconds: 320),
          curve: Curves.easeOutCubic,
          child: AnimatedOpacity(
            opacity: _shown ? 1 : 0,
            duration: const Duration(milliseconds: 240),
            child: Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Center(
                child: Material(
                  color: const Color(0x80000000), // black, 50%
                  borderRadius: BorderRadius.circular(24),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 20,
                      vertical: 11,
                    ),
                    child: Text(
                      _online ? l10n.backOnline : l10n.noInternet,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        decoration: TextDecoration.none,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
