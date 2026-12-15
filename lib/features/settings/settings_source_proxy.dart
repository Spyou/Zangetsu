part of 'settings_screen.dart';

extension _SourceProxySettings on _SettingsScreenState {
  Future<void> _editSourceProxy() async {
    final changed = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _SourceProxySheet(proxy: sl<SourceProxy>()),
    );
    if (changed == true && mounted) _refreshSettings();
  }
}

class _SourceProxySheet extends StatefulWidget {
  const _SourceProxySheet({required this.proxy});

  final SourceProxy proxy;

  @override
  State<_SourceProxySheet> createState() => _SourceProxySheetState();
}

class _SourceProxySheetState extends State<_SourceProxySheet> {
  late final _host = TextEditingController(text: widget.proxy.config?.host);
  late final _port = TextEditingController(
    text: widget.proxy.config?.port.toString(),
  );
  late final _username = TextEditingController(
    text: widget.proxy.config?.username,
  );
  late final _password = TextEditingController(
    text: widget.proxy.config?.password,
  );
  late var _protocol =
      widget.proxy.config?.protocol ?? SourceProxyProtocol.http;
  bool _busy = false;
  bool _showPassword = false;
  String? _status;

  @override
  void dispose() {
    _host.dispose();
    _port.dispose();
    _username.dispose();
    _password.dispose();
    super.dispose();
  }

  SourceProxyConfig _readConfig() {
    final port = _port.text.trim();
    return SourceProxyConfig(
      protocol: _protocol,
      host: _host.text,
      port: port.isEmpty
          ? (_protocol == SourceProxyProtocol.http ? 8080 : 1080)
          : int.tryParse(port) ?? 0,
      username: _username.text.trim(),
      password: _password.text,
    );
  }

  Future<void> _run({bool test = false, bool clear = false}) async {
    if (_busy) return;
    final SourceProxyConfig? config;
    try {
      config = clear ? null : _readConfig();
    } on FormatException catch (error) {
      setState(() => _status = error.message);
      return;
    }
    setState(() {
      _busy = true;
      _status = test ? 'Testing proxy…' : null;
    });
    try {
      if (test) {
        final elapsed = await widget.proxy.test(config!);
        if (mounted) {
          setState(() => _status = 'Connected in ${elapsed.inMilliseconds} ms');
        }
      } else {
        await widget.proxy.save(config);
        if (mounted) Navigator.of(context).pop(true);
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _status = test
              ? 'Could not connect through this proxy.'
              : 'Could not update the proxy settings.';
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _clearStatus() {
    if (_status != null) setState(() => _status = null);
  }

  Widget _field(
    TextEditingController controller,
    String label, {
    required IconData icon,
    String? hint,
    TextInputType? keyboardType,
    bool password = false,
  }) {
    final scheme = Theme.of(context).colorScheme;
    final border = OutlineInputBorder(
      borderRadius: BorderRadius.circular(16),
      borderSide: BorderSide(color: SettingsPresentation.borderColor(context)),
    );
    return TextField(
      controller: controller,
      enabled: !_busy,
      keyboardType: keyboardType,
      obscureText: password && !_showPassword,
      autocorrect: false,
      enableSuggestions: !password,
      onChanged: (_) => _clearStatus(),
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        filled: true,
        fillColor: scheme.onSurface.withValues(alpha: 0.04),
        prefixIcon: Icon(icon, size: 19),
        border: border,
        enabledBorder: border,
        suffixIcon: password
            ? IconButton(
                tooltip: _showPassword ? 'Hide password' : 'Show password',
                icon: Icon(
                  _showPassword
                      ? Icons.visibility_off_outlined
                      : Icons.visibility_outlined,
                  size: 19,
                ),
                onPressed: () => setState(() => _showPassword = !_showPassword),
              )
            : null,
      ),
    );
  }

  Widget _fieldPair(Widget first, Widget second, {int firstFlex = 1}) =>
      LayoutBuilder(
        builder: (context, constraints) {
          if (constraints.maxWidth < 340 ||
              MediaQuery.textScalerOf(context).scale(14) > 18) {
            return Column(children: [first, const SizedBox(height: 8), second]);
          }
          return Row(
            children: [
              Expanded(flex: firstFlex, child: first),
              const SizedBox(width: 8),
              Expanded(child: second),
            ],
          );
        },
      );

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final scheme = Theme.of(context).colorScheme;
    final sectionStyle = AppText.caption.copyWith(
      color: SettingsPresentation.subtitleColor(context),
      fontWeight: FontWeight.w600,
    );
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SettingsSheetSurface(
        title: 'Source proxy',
        subtitle:
            'Routes source requests (JS, CloudStream, Aniyomi, Mihon, novels) through a proxy. Video playback uses its own connection.',
        body: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight:
                (MediaQuery.sizeOf(context).height -
                    MediaQuery.viewInsetsOf(context).bottom) *
                0.65,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Flexible(
                child: ListView(
                  shrinkWrap: true,
                  keyboardDismissBehavior:
                      ScrollViewKeyboardDismissBehavior.onDrag,
                  padding: const EdgeInsets.fromLTRB(20, 14, 20, 16),
                  children: [
                    Text('Protocol', style: sectionStyle),
                    const SizedBox(height: 8),
                    SegmentedButton<SourceProxyProtocol>(
                      showSelectedIcon: false,
                      segments: const [
                        ButtonSegment(
                          value: SourceProxyProtocol.http,
                          label: Text('HTTP'),
                        ),
                        ButtonSegment(
                          value: SourceProxyProtocol.socks5,
                          label: Text('SOCKS5'),
                        ),
                      ],
                      selected: {_protocol},
                      onSelectionChanged: _busy
                          ? null
                          : (value) {
                              setState(() {
                                _protocol = value.single;
                                _status = null;
                              });
                            },
                    ),
                    const SizedBox(height: 16),
                    Text('Server', style: sectionStyle),
                    const SizedBox(height: 8),
                    _fieldPair(
                      _field(
                        _host,
                        'Host',
                        icon: Icons.dns_outlined,
                        keyboardType: TextInputType.url,
                      ),
                      _field(
                        _port,
                        'Port',
                        icon: Icons.tag_rounded,
                        keyboardType: TextInputType.number,
                        hint: _protocol == SourceProxyProtocol.http
                            ? '8080'
                            : '1080',
                      ),
                      firstFlex: 2,
                    ),
                    const SizedBox(height: 16),
                    Text('Authentication (optional)', style: sectionStyle),
                    const SizedBox(height: 8),
                    _fieldPair(
                      _field(
                        _username,
                        'Username',
                        icon: Icons.person_outline_rounded,
                      ),
                      _field(
                        _password,
                        l.password,
                        icon: Icons.lock_outline_rounded,
                        password: true,
                      ),
                    ),
                    const SizedBox(height: 16),
                    DecoratedBox(
                      decoration: BoxDecoration(
                        color: scheme.onSurface.withValues(alpha: 0.04),
                        borderRadius: BorderRadius.circular(16),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 6,
                        ),
                        child: Row(
                          children: [
                            OutlinedButton(
                              onPressed: _busy ? null : () => _run(test: true),
                              child: const Text('Test'),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Semantics(
                                liveRegion: true,
                                child: Text(
                                  _status ??
                                      'Check the connection before saving.',
                                  style: sectionStyle,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
                child: Wrap(
                  alignment: WrapAlignment.end,
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    if (widget.proxy.config != null)
                      TextButton(
                        onPressed: _busy ? null : () => _run(clear: true),
                        child: Text(l.clear),
                      ),
                    TextButton(
                      onPressed: _busy
                          ? null
                          : () => Navigator.of(context).pop(),
                      child: Text(l.cancel),
                    ),
                    FilledButton(
                      onPressed: _busy ? null : _run,
                      child: Text(l.save),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
