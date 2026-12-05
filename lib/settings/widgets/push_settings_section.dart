import 'package:material_ui/material_ui.dart';
import 'package:matrix/matrix.dart';
import 'package:provider/provider.dart';
import 'package:easy_localization/easy_localization.dart';

import '/shared/services/unified_push_service.dart';
import '/shared/services/apns_push_service.dart';

/// Push settings: what is allowed to wake this device.
///
/// Deliberately visible even when nothing is installed, because "push is off and
/// here is why" beats an option that quietly disappears. Android and Linux ask for
/// a UnifiedPush distributor, which the user installs themselves. iOS asks for the
/// address of a push gateway instead, because Apple delivers to nobody else; web
/// renders nothing, having no background process to wake.
class PushSettingsSection extends StatefulWidget {
  const PushSettingsSection({super.key});

  @override
  State<PushSettingsSection> createState() => _PushSettingsSectionState();
}

class _PushSettingsSectionState extends State<PushSettingsSection> {
  Client get client => Provider.of<Client>(context, listen: false);

  String? _distributor;
  List<String> _available = const [];

  String? _gateway;
  String _apnsStatus = 'unknown';
  bool _apnsPublished = false;

  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final distributor = await UnifiedPushService.currentDistributor();
    final available = await UnifiedPushService.availableDistributors();
    final gateway = await ApnsPushService.gateway();
    final pushkey = await ApnsPushService.storedPushkey();
    final status = await ApnsPushService.status();
    if (!mounted) return;
    setState(() {
      _distributor = distributor;
      _available = available;
      _gateway = gateway;
      _apnsPublished = pushkey != null;
      _apnsStatus = status;
      _loading = false;
    });
  }

  // ── UnifiedPush (Android, Linux) ──────────────────────────────────────────

  Future<void> _choose() async {
    final distributors = await UnifiedPushService.availableDistributors();
    if (!mounted) return;
    if (distributors.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('settings.push.none_installed'.tr())),
      );
      return;
    }

    final selected = await showDialog<String>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text('settings.push.choose_title'.tr()),
        children: [
          for (final distributor in distributors)
            SimpleDialogOption(
              onPressed: () => Navigator.of(ctx).pop(distributor),
              child: Text(_distributorName(distributor)),
            ),
        ],
      ),
    );
    if (selected == null) return;

    await UnifiedPushService.enable(selected);
    if (!mounted) return;
    await _load();
  }

  Future<void> _disableDistributor() async {
    if (await _confirmTurnOff() != true) return;

    await UnifiedPushService.stop(client);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('settings.push.disabled_toast'.tr())),
    );
    await _load();
  }

  Future<bool?> _confirmTurnOff() => showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text('settings.push.disable_title'.tr()),
      content: Text('settings.push.disable_body'.tr()),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(false),
          child: Text('cancel'.tr()),
        ),
        FilledButton(
          onPressed: () => Navigator.of(ctx).pop(true),
          child: Text('approve'.tr()),
        ),
      ],
    ),
  );

  /// Distributors identify themselves by package name; only the last segment is
  /// worth showing to a user.
  static String _distributorName(String distributor) {
    final segments = distributor.split('.')..removeWhere((s) => s.isEmpty);
    if (segments.isEmpty) return distributor;
    final last = segments.last;
    return last[0].toUpperCase() + last.substring(1);
  }

  // ── APNs (iOS) ────────────────────────────────────────────────────────────

  Future<void> _enterGateway() async {
    final controller = TextEditingController(text: _gateway ?? '');
    final formKey = GlobalKey<FormState>();

    final entered = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('settings.push.gateway_title'.tr()),
        content: Form(
          key: formKey,
          child: TextFormField(
            controller: controller,
            keyboardType: TextInputType.url,
            autocorrect: false,
            decoration: InputDecoration(
              prefixText: 'https://',
              labelText: 'settings.push.gateway_label'.tr(),
              helperText: 'settings.push.gateway_helper'.tr(),
              helperMaxLines: 5,
            ),
            validator: (value) =>
                ApnsPushService.normalizeGateway(value ?? '') == null
                ? 'settings.push.gateway_invalid'.tr()
                : null,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: Text('cancel'.tr()),
          ),
          FilledButton(
            onPressed: () {
              if (formKey.currentState?.validate() ?? false) {
                Navigator.of(ctx).pop(controller.text);
              }
            },
            child: Text('settings.push.gateway_save'.tr()),
          ),
        ],
      ),
    );
    controller.dispose();
    if (entered == null || !mounted) return;

    final accepted = await ApnsPushService.enable(client, entered);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          accepted
              ? 'settings.push.gateway_saved'.tr()
              : 'settings.push.gateway_invalid'.tr(),
        ),
      ),
    );
    await _load();
  }

  Future<void> _disableGateway() async {
    if (await _confirmTurnOff() != true) return;

    await ApnsPushService.disable(client);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('settings.push.disabled_toast'.tr())),
    );
    await _load();
  }

  static String _host(String gateway) {
    final uri = Uri.tryParse(gateway);
    return (uri == null || uri.host.isEmpty) ? gateway : uri.host;
  }

  // ── Layout ────────────────────────────────────────────────────────────────

  Widget _section({
    required bool enabled,
    required bool showChevron,
    required Widget title,
    required Widget subtitle,
    required VoidCallback? onTap,
    required Widget hint,
  }) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(left: 4),
          child: Text(
            'settings.push.label'.tr().toUpperCase(),
            style: theme.textTheme.labelSmall?.copyWith(
              fontWeight: FontWeight.w600,
              letterSpacing: 1.2,
              color: colorScheme.onSurfaceVariant.withValues(alpha: 0.6),
            ),
          ),
        ),
        const SizedBox(height: 8),
        Container(
          decoration: BoxDecoration(
            color: theme.cardTheme.color ?? colorScheme.surface,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: colorScheme.outlineVariant.withValues(alpha: 0.3),
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: ListTile(
            leading: Icon(
              enabled
                  ? Icons.notifications_active_outlined
                  : Icons.notifications_off_outlined,
              color: colorScheme.onSurfaceVariant,
              size: 22,
            ),
            title: title,
            subtitle: subtitle,
            trailing: showChevron
                ? Icon(
                    Icons.chevron_right,
                    color: colorScheme.onSurfaceVariant.withValues(alpha: 0.5),
                    size: 20,
                  )
                : null,
            onTap: onTap,
          ),
        ),
        const SizedBox(height: 6),
        Padding(
          padding: const EdgeInsets.only(left: 4),
          child: DefaultTextStyle.merge(
            style: theme.textTheme.bodySmall?.copyWith(
              color: colorScheme.onSurfaceVariant.withValues(alpha: 0.7),
            ),
            child: hint,
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) return const SizedBox.shrink();
    if (UnifiedPushService.isSupported) return _buildDistributor();
    if (ApnsPushService.isSupported) return _buildApns();
    return const SizedBox.shrink();
  }

  Widget _buildDistributor() {
    final enabled = _distributor != null;

    return _section(
      enabled: enabled,
      showChevron: !enabled,
      onTap: enabled ? _disableDistributor : _choose,
      title: Text(
        enabled
            ? 'settings.push.title_on'.tr(
                args: [_distributorName(_distributor!)],
              )
            : 'settings.push.title_off'.tr(),
      ),
      subtitle: Text(
        enabled
            ? 'settings.push.subtitle_on'.tr()
            : _available.isEmpty
            ? 'settings.push.none_installed'.tr()
            : 'settings.push.subtitle_off'.tr(),
      ),
      hint: Text('settings.push.distributor_hint'.tr()),
    );
  }

  Widget _buildApns() {
    final enabled = _gateway != null;
    // Apple decides whether a wake-up may be shown at all, and a gateway cannot
    // do anything about that, so say which of the two is missing.
    final denied = _apnsStatus == 'denied';

    return _section(
      enabled: enabled,
      showChevron: true,
      onTap: enabled ? _disableGateway : _enterGateway,
      title: Text(
        enabled
            ? 'settings.push.title_on'.tr(args: [_host(_gateway!)])
            : 'settings.push.title_off'.tr(),
      ),
      subtitle: Text(
        denied
            ? 'settings.push.apns_denied'.tr()
            : !enabled
            ? 'settings.push.apns_subtitle_off'.tr()
            : _apnsPublished
            ? 'settings.push.apns_subtitle_on'.tr()
            : 'settings.push.apns_waiting'.tr(),
      ),
      hint: Text('settings.push.apns_hint'.tr()),
    );
  }
}
