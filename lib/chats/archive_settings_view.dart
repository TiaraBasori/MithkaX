//
//  archive_settings_view.dart
//
//  The archive's own settings page, exteraless's ArchiveSettingsActivity: the
//  three global privacy switches that decide what the Archive keeps.
//

import 'package:flutter/material.dart';
import 'package:mithka/l10n/app_localizations.dart';

import '../components/app_icons.dart';
import '../components/toast.dart';
import '../components/ui_components.dart';
import '../tdlib/json_helpers.dart';
import '../tdlib/td_client.dart';
import '../theme/app_theme.dart';

/// The switches the server keeps in `globalPrivacySettings`.
///
/// exteraless writes the whole object back on every change; so does this page,
/// so a toggle never resets a sibling the page did not touch.
class ArchiveSettingsView extends StatefulWidget {
  const ArchiveSettingsView({
    super.key,
    this.showBackButton = true,
    this.showFolderChats = true,
  });

  final bool showBackButton;

  /// exteraless hides the folder switch when the account has no folders beyond
  /// All: there is nothing for it to keep archived.
  final bool showFolderChats;

  @override
  State<ArchiveSettingsView> createState() => _ArchiveSettingsViewState();
}

class _ArchiveSettingsViewState extends State<ArchiveSettingsView> {
  static const _unmutedKey = 'keep_archived_unmuted';
  static const _foldersKey = 'keep_archived_folders';
  static const _nonContactsKey = 'archive_and_mute_new_noncontact_peers';

  /// The server's whole settings object, kept so a write can echo the fields
  /// this page does not own.
  Map<String, dynamic>? _settings;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final response = await TdClient.shared.query({
        '@type': 'getGlobalPrivacySettings',
      });
      if (!mounted) return;
      setState(() {
        _settings = Map<String, dynamic>.from(response);
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _loading = false);
      showToast(context, AppStringKeys.archiveSettingsLoadFailed);
    }
  }

  bool _flag(String key) => _settings?.boolean(key) ?? false;

  Future<void> _setFlag(String key, bool value) async {
    final current = _settings;
    if (current == null || current.boolean(key) == value) return;
    // The switch answers the tap immediately; a rejected write puts it back.
    final next = Map<String, dynamic>.from(current)..[key] = value;
    setState(() => _settings = next);
    try {
      await TdClient.shared.query({
        '@type': 'setGlobalPrivacySettings',
        'settings': next,
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _settings = current);
      showToast(context, AppStringKeys.archiveSettingsSaveFailed);
    }
  }

  @override
  Widget build(BuildContext context) {
    return SettingsPageScaffold(
      title: AppStringKeys.archiveSettingsTitle,
      showBackButton: widget.showBackButton,
      onBack: () => Navigator.of(context).pop(),
      child: _loading
          ? const Padding(
              padding: EdgeInsets.only(top: AppSpacing.xxl),
              child: Center(child: CircularProgressIndicator()),
            )
          : SettingsListView(
              children: [
                _section(
                  headerKey: AppStringKeys.archiveSettingsUnmutedChats,
                  switchLabel: AppStringKeys.archiveSettingsUnmutedChatsAlways,
                  infoKey: AppStringKeys.archiveSettingsUnmutedChatsInfo,
                  key: _unmutedKey,
                  icon: HeroAppIcons.bell,
                  rowKey: 'archive-settings-unmuted',
                ),
                if (widget.showFolderChats)
                  _section(
                    headerKey: AppStringKeys.archiveSettingsFolderChats,
                    switchLabel: AppStringKeys.archiveSettingsFolderChatsAlways,
                    infoKey: AppStringKeys.archiveSettingsFolderChatsInfo,
                    key: _foldersKey,
                    icon: HeroAppIcons.folder,
                    rowKey: 'archive-settings-folders',
                  ),
                _section(
                  headerKey: AppStringKeys.archiveSettingsUnknownChats,
                  switchLabel: AppStringKeys.archiveSettingsUnknownChatsAlways,
                  infoKey: AppStringKeys.archiveSettingsUnknownChatsInfo,
                  key: _nonContactsKey,
                  icon: HeroAppIcons.userPlus,
                  rowKey: 'archive-settings-non-contacts',
                ),
              ],
            ),
    );
  }

  Widget _section({
    required String headerKey,
    required String switchLabel,
    required String infoKey,
    required String key,
    required AppIconData icon,
    required String rowKey,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsSection(
          titleKey: headerKey,
          rows: [
            SettingsSwitchRow(
              key: ValueKey(rowKey),
              title: AppStrings.t(switchLabel),
              value: _flag(key),
              leading: SettingsLeadingIcon(icon: icon),
              onChanged: (value) => _setFlag(key, value),
            ),
          ],
        ),
        SettingsNote(text: infoKey),
      ],
    );
  }
}
