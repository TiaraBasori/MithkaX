//
//  auto_delete_view.dart
//
//  自动删除消息 — one menu for both deletion timers: the account-wide default
//  for new chats (getDefaultMessageAutoDeleteTime / setDefault...) and the
//  client-side scheduled deletion of this account's messages in groups that
//  have no server timer (GroupScheduledDeletionController).
//

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:mithka/l10n/app_localizations.dart';

import '../../chat/group_scheduled_deletion.dart';
import '../../components/app_icons.dart';
import '../../components/error_toast.dart';
import '../../components/ui_components.dart';
import '../../tdlib/json_helpers.dart';
import '../../tdlib/td_client.dart';

/// The timer in words; other apps offer lengths that are not in the list here.
String autoDeleteLabel(int seconds) {
  for (final option in _options) {
    if (option.seconds == seconds) return AppStrings.t(option.title);
  }
  return AppStrings.t(AppStringKeys.accountSecurityInactivityDaysValue1, {
    'value1': (seconds / 86400).ceil(),
  });
}

/// getDefaultMessageAutoDeleteTime answers with the time at the top level or
/// nested under message_auto_delete_time.
int autoDeleteSecondsFrom(Map<String, dynamic> answer) =>
    answer.integer('time') ??
    answer.obj('message_auto_delete_time')?.integer('time') ??
    0;

/// One radio choice: a display title and its auto-delete duration in seconds
/// (0 = off).
class _Option {
  const _Option(this.title, this.seconds);
  final String title;
  final int seconds;
}

const List<_Option> _options = [
  _Option(AppStringKeys.chatInfoAutoDeleteOff, 0),
  _Option(AppStringKeys.autoDeleteAfterOneDay, 86400),
  _Option(AppStringKeys.autoDeleteAfterOneWeek, 604800),
  _Option(AppStringKeys.autoDeleteAfterOneMonth, 2592000),
];

class AutoDeleteView extends StatefulWidget {
  const AutoDeleteView({super.key});

  @override
  State<AutoDeleteView> createState() => _AutoDeleteViewState();
}

class _AutoDeleteViewState extends State<AutoDeleteView> {
  final TdClient _client = TdClient.shared;

  /// Null while the current value is unknown, so a failed load never reads Off.
  int? _selected;

  bool _loading = true;
  bool _everLoaded = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final res = await _client.query({
        '@type': 'getDefaultMessageAutoDeleteTime',
      });
      final seconds = autoDeleteSecondsFrom(res);
      if (mounted) {
        setState(() {
          _selected = seconds;
        });
      }
      _everLoaded = true;
    } catch (error) {
      if (mounted) {
        if (!_everLoaded) {
          setState(() => _loading = false);
          return;
        }
        showErrorToast(context, error);
      }
    }
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _set(int seconds) async {
    if (seconds == _selected) return;
    final previous = _selected;
    setState(() => _selected = seconds);
    try {
      await _client.query({
        '@type': 'setDefaultMessageAutoDeleteTime',
        'message_auto_delete_time': {
          '@type': 'messageAutoDeleteTime',
          'time': seconds,
        },
      });
    } catch (error) {
      if (!mounted) return;
      setState(() => _selected = previous);
      showErrorToast(context, error);
    }
  }

  /// Picking a client-side delay both sets it and turns the scheduler on;
  /// 「关闭」 is the radio option that turns it off, not a separate switch.
  Future<void> _selectClientDuration(int seconds) async {
    final controller = GroupScheduledDeletionController.shared;
    await controller.setDurationSeconds(seconds);
    await controller.setEnabled(true);
  }

  @override
  Widget build(BuildContext context) {
    final controller = GroupScheduledDeletionController.shared;
    return SettingsPageScaffold(
      title: AppStringKeys.chatInfoAutoDeleteMessages,
      onBack: () => Navigator.of(context).pop(),
      child: _loading
          ? const Center(child: AppActivityIndicator(size: 24))
          : SettingsListView(
              children: [
                SettingsSection(
                  titleKey: AppStringKeys.autoDeleteNewChatsSection,
                  rows: [
                    for (final option in _options)
                      SettingsRow(
                        title: option.title,
                        showChevron: false,
                        onTap: () => _set(option.seconds),
                        trailing: _selected == option.seconds
                            ? const AppIcon(HeroAppIcons.check, size: 18)
                            : null,
                      ),
                  ],
                ),
                SettingsNote(
                  text: AppStrings.t(AppStringKeys.autoDeleteDescription),
                ),
                ListenableBuilder(
                  listenable: controller,
                  builder: (context, _) => SettingsSection(
                    titleKey: AppStringKeys.scheduledDeleteTitle,
                    rows: [
                      SettingsRow(
                        key: const ValueKey('scheduled-delete-off'),
                        title: AppStringKeys.chatInfoAutoDeleteOff,
                        showChevron: false,
                        onTap: () => unawaited(controller.setEnabled(false)),
                        trailing: !controller.enabled
                            ? const AppIcon(HeroAppIcons.check, size: 18)
                            : null,
                      ),
                      for (final seconds
                          in GroupScheduledDeletionController
                              .durationOptionsSeconds)
                        SettingsRow(
                          key: ValueKey('scheduled-delete-$seconds'),
                          title:
                              GroupScheduledDeletionController.durationLabelKey(
                                seconds,
                              ),
                          showChevron: false,
                          onTap: () =>
                              unawaited(_selectClientDuration(seconds)),
                          trailing:
                              controller.enabled &&
                                  controller.durationSeconds == seconds
                              ? const AppIcon(HeroAppIcons.check, size: 18)
                              : null,
                        ),
                    ],
                  ),
                ),
                SettingsNote(
                  text: AppStrings.t(AppStringKeys.scheduledDeleteNote),
                ),
              ],
            ),
    );
  }
}
