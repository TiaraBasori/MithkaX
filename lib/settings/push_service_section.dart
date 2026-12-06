//
//  push_service_section.dart
//
//  The Android push transport picker on the notification settings screen:
//  in-app keep-alive, Google FCM, UnifiedPush and microG, plus the UnifiedPush
//  gateway and the resident-notification switch. Exteraless's Push Service
//  Type block is the reference.
//

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';

import '../components/app_icons.dart';
import '../components/ui_components.dart';
import '../l10n/app_localizations.dart';
import '../notifications/auto_start_permission.dart';
import '../notifications/battery_optimization.dart';
import '../notifications/notification_controller.dart';
import '../notifications/push_device_registrar.dart';
import '../notifications/push_service_settings.dart';
import '../theme/app_motion.dart';
import '../theme/app_theme.dart';
import 'profile_account/edit_field_view.dart';

class PushServiceSection extends StatefulWidget {
  const PushServiceSection({super.key});

  @override
  State<PushServiceSection> createState() => _PushServiceSectionState();
}

class _PushServiceSectionState extends State<PushServiceSection>
    with WidgetsBindingObserver {
  final PushServiceSettings _settings = PushServiceSettings.shared;
  final PushServiceStatus _status = PushServiceStatus.shared;
  final BatteryOptimizationStatus _battery = BatteryOptimizationStatus.shared;
  final AutoStartPermission _autoStart = AutoStartPermission.shared;
  bool _notificationsOn =
      NotificationController.shared.systemNotificationsAvailable;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _settings.addListener(_changed);
    _status.addListener(_changed);
    _battery.addListener(_changed);
    _autoStart.addListener(_changed);
    unawaited(_settings.ensureInitialized());
    unawaited(_battery.refresh());
    unawaited(_autoStart.refresh());
    // Opening this page is a user gesture: if the OS never answered the
    // permission question, this is the moment to ask it.
    unawaited(NotificationController.shared.requestPermissions());
    unawaited(_refreshNotifications());
  }

  Future<void> _refreshNotifications() async {
    await NotificationController.shared.refreshNotificationAvailability();
    if (!mounted) return;
    setState(() {
      _notificationsOn =
          NotificationController.shared.systemNotificationsAvailable;
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _settings.removeListener(_changed);
    _status.removeListener(_changed);
    _battery.removeListener(_changed);
    _autoStart.removeListener(_changed);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // The exemption dialog is another app's screen: the reply arrives as a
    // resume, and the state read while the dialog was still open is stale.
    if (state == AppLifecycleState.resumed) {
      unawaited(_battery.refresh());
      unawaited(_autoStart.refresh());
      unawaited(_refreshNotifications());
    }
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  String _label(PushServiceKind kind) => AppStrings.t(kind.l10nKey);

  String _description(PushServiceKind kind) => AppStrings.t(switch (kind) {
    PushServiceKind.inApp => 'mithkaxPushServiceInAppDescription',
    PushServiceKind.fcm => 'mithkaxPushServiceFcmDescription',
    PushServiceKind.unifiedPush => 'mithkaxPushServiceUnifiedDescription',
    PushServiceKind.microG => 'mithkaxPushServiceMicroGDescription',
  });

  String get _statusText {
    if (_status.error == 'no_distributor' ||
        _status.error == 'unified_unavailable') {
      return AppStrings.t('mithkaxPushServiceStatusNoDistributor');
    }
    if (_status.error == 'notifications_disabled') {
      return AppStrings.t('mithkaxPushServiceStatusNotificationsOff');
    }
    if (_status.error == 'fcm_unavailable' ||
        _status.error == 'registration_failed') {
      return AppStrings.t('mithkaxPushServiceStatusUnavailable');
    }
    if (_settings.kind == PushServiceKind.inApp) {
      return AppStrings.t('mithkaxPushServiceStatusActive');
    }
    if (_status.registered) {
      return AppStrings.t('mithkaxPushServiceStatusActive');
    }
    if (_status.keepAlive) {
      return AppStrings.t('mithkaxPushServiceStatusFallback');
    }
    return AppStrings.t('mithkaxPushServiceStatusRegistering');
  }

  bool get _hasError => _status.error != null;

  Future<void> _retry() async {
    await PushDeviceRegistrar.shared.retry();
  }

  Future<void> _pickKind() async {
    final selected = await showAppModalSheet<PushServiceKind>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) => Padding(
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 24),
        child: SettingsCard(
          children: [
            for (final kind in availablePushServiceKinds())
              SettingsRow(
                key: ValueKey('mithkax-push-kind-${kind.name}'),
                title: _label(kind),
                subtitle: _description(kind),
                subtitleMaxLines: null,
                leading: SettingsLeadingIcon(
                  icon: switch (kind) {
                    PushServiceKind.inApp => HeroAppIcons.towerBroadcast,
                    PushServiceKind.fcm => HeroAppIcons.cloud,
                    PushServiceKind.unifiedPush => HeroAppIcons.paperPlane,
                    PushServiceKind.microG => HeroAppIcons.server,
                  },
                ),
                trailing: kind == _settings.kind
                    ? AppIcon(
                        HeroAppIcons.check,
                        size: AppIconSize.md,
                        color: AppTheme.brand,
                      )
                    : null,
                showChevron: false,
                onTap: () => Navigator.of(sheetContext).pop(kind),
              ),
          ],
        ),
      ),
    );
    if (selected == null || selected == _settings.kind) return;
    await _settings.setKind(selected);
  }

  Future<void> _editGateway() async {
    final value = await Navigator.of(context).push<String>(
      AppPageRoute<String>(
        pageBuilder: (_, _, _) => EditFieldView(
          title: AppStrings.t('mithkaxPushServiceGateway'),
          initial: _settings.gatewayDisplay,
          keyboardType: TextInputType.url,
        ),
      ),
    );
    if (value == null) return;
    await _settings.setGateway(value);
  }

  @override
  Widget build(BuildContext context) {
    final kind = _settings.kind;
    return Column(
      key: const ValueKey('mithkax-push-service-section'),
      mainAxisSize: MainAxisSize.min,
      children: [
        SettingsSection(
          titleKey: 'mithkaxPushServiceTitle',
          rows: [
            SettingsRow(
              key: const ValueKey('mithkax-push-service-mode'),
              title: AppStrings.t('mithkaxPushServiceMode'),
              value: _label(kind),
              leading: const SettingsLeadingIcon(
                icon: HeroAppIcons.towerBroadcast,
              ),
              onTap: _pickKind,
            ),
            if (kind == PushServiceKind.unifiedPush) ...[
              SettingsRow(
                key: const ValueKey('mithkax-push-gateway'),
                title: AppStrings.t('mithkaxPushServiceGateway'),
                value: _settings.gatewayDisplay,
                leading: const SettingsLeadingIcon(icon: HeroAppIcons.link),
                onTap: _editGateway,
              ),
              SettingsRow(
                key: const ValueKey('mithkax-push-distributor'),
                title: AppStrings.t('mithkaxPushServiceDistributor'),
                value:
                    _status.distributor ??
                    AppStrings.t('mithkaxPushServiceDistributorUnset'),
                leading: const SettingsLeadingIcon(icon: HeroAppIcons.server),
                showChevron: false,
              ),
            ],
            SettingsRow(
              key: const ValueKey('mithkax-push-service-status'),
              title: AppStrings.t('mithkaxPushServiceStatus'),
              value: _statusText,
              leading: const SettingsLeadingIcon(icon: HeroAppIcons.circleInfo),
              showChevron: false,
            ),
            if (_status.detail != null)
              SettingsRow(
                key: const ValueKey('mithkax-push-service-detail'),
                title: AppStrings.t('mithkaxPushServiceErrorDetail'),
                value: _status.detail!,
                leading: const SettingsLeadingIcon(
                  icon: HeroAppIcons.triangleExclamation,
                ),
                showChevron: false,
                onTap: () => unawaited(_copyDetail(context)),
              ),
            if (!_notificationsOn || _status.error == 'notifications_disabled')
              SettingsRow(
                key: const ValueKey('mithkax-push-open-notification-settings'),
                title: AppStrings.t(
                  'mithkaxPushServiceOpenNotificationSettings',
                ),
                leading: const SettingsLeadingIcon(icon: HeroAppIcons.bell),
                onTap: () => unawaited(openAppSettings()),
              ),
            if (_hasError)
              SettingsRow(
                key: const ValueKey('mithkax-push-service-retry'),
                title: AppStrings.t('mithkaxPushServiceRetry'),
                leading: const SettingsLeadingIcon(
                  icon: HeroAppIcons.arrowsRotate,
                ),
                showChevron: false,
                onTap: () => unawaited(_retry()),
              ),
          ],
        ),
        SettingsNote(text: AppStrings.t('mithkaxPushServiceRestartNote')),
        // A device permission, not a transport option: it stays outside the
        // picker card, and once granted there is nothing left to do here.
        if (_battery.exempt == false) ...[
          const SizedBox(height: AppSpacing.md),
          SettingsSection(
            titleKey: 'mithkaxPushServiceBatterySection',
            rows: [
              SettingsRow(
                key: const ValueKey('mithkax-push-battery-optimization'),
                title: AppStrings.t('mithkaxPushServiceBattery'),
                value: AppStrings.t('mithkaxPushServiceBatteryRestricted'),
                leading: const SettingsLeadingIcon(icon: HeroAppIcons.battery),
                onTap: () => unawaited(_battery.request()),
              ),
            ],
          ),
          SettingsNote(text: AppStrings.t('mithkaxPushServiceBatteryNote')),
        ],
        // The vendor autostart switch: without it the system may refuse to
        // restart the process (or its keep-alive service) after the task is
        // swiped, and background notifications stop arriving.
        if (_autoStart.shouldOffer) ...[
          const SizedBox(height: AppSpacing.md),
          SettingsSection(
            titleKey: 'mithkaxAutoStartSection',
            rows: [
              SettingsRow(
                key: const ValueKey('mithkax-push-auto-start'),
                title: AppStrings.t('mithkaxAutoStartTitle'),
                // Only a readable state can claim "not allowed"; on a ROM
                // that cannot report it the row is just a pointer.
                value: _autoStart.granted == false
                    ? AppStrings.t('mithkaxAutoStartValue')
                    : '',
                leading: const SettingsLeadingIcon(icon: HeroAppIcons.flash),
                onTap: () => unawaited(_autoStart.request()),
              ),
            ],
          ),
          SettingsNote(text: AppStrings.t('mithkaxAutoStartNote')),
        ],
      ],
    );
  }

  Future<void> _copyDetail(BuildContext context) async {
    final detail = _status.detail;
    if (detail == null) return;
    await Clipboard.setData(ClipboardData(text: detail));
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(AppStrings.t('mithkaxPushServiceErrorCopied'))),
    );
  }
}
