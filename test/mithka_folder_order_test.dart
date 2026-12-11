import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mithka/chats/chat_folder_tab_menu.dart';
import 'package:mithka/chats/chat_list_view_model.dart';
import 'package:mithka/chats/local_folder_order_store.dart';
import 'package:mithka/components/app_icons.dart';
import 'package:mithka/components/chat_folder_icons.dart';
import 'package:mithka/l10n/app_localizations.dart';
import 'package:mithka/settings/chat_folder_management_view.dart';
import 'package:mithka/settings/chat_folder_service.dart';
import 'package:mithka/settings/local_premium.dart';
import 'package:mithka/theme/app_theme.dart';
import 'package:mithka/theme/theme_controller.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

// The folder order surfaces must stay usable with many folders, must only
// offer the main-list move when the account is entitled to it, and must show
// what Telegram actually stores: the main list's own position, the
// local-premium copy on this device, and each folder's icon.

ChatFolderRecord folderRecord(int id, String title, {String icon = 'Custom'}) =>
    ChatFolderRecord(
      id: id,
      title: title,
      raw: {
        '@type': 'chatFolder',
        'name': {
          '@type': 'chatFolderName',
          'text': {'@type': 'formattedText', 'text': title},
        },
        'icon': {'@type': 'chatFolderIcon', 'name': icon},
      },
      hasInviteLinks: false,
    );

ChatFolderService recordingService(List<Map<String, dynamic>> sent) =>
    ChatFolderService(
      query: (request) async {
        sent.add(request);
        return {'@type': 'ok'};
      },
    );

Widget appShell(Widget home) => MaterialApp(
  locale: const Locale('en'),
  localizationsDelegates: const [AppLocalizations.delegate],
  supportedLocales: AppLocalizations.supportedLocales,
  theme: ThemeData(extensions: [AppColors.light]),
  home: Scaffold(body: home),
);

Future<void> pumpSheet(
  WidgetTester tester,
  List<ChatFolderRecord> folders, {
  int mainListPosition = 0,
  bool canMoveMainList = true,
  bool saveMainListOnServer = true,
  ValueChanged<int>? onMainListPositionSaved,
  ChatFolderService? service,
}) => tester.pumpWidget(
  appShell(
    ChatFolderReorderSheet(
      folders: folders,
      mainListPosition: mainListPosition,
      service: service ?? recordingService(<Map<String, dynamic>>[]),
      canMoveMainList: canMoveMainList,
      saveMainListOnServer: saveMainListOnServer,
      onMainListPositionSaved: onMainListPositionSaved,
    ),
  ),
);

ChatFolderService settingsService() => ChatFolderService(
  query: (request) async {
    if (request['@type'] == 'getChatFolder') {
      final id = request['chat_folder_id'] as int;
      return {
        '@type': 'chatFolder',
        'id': id,
        'name': {
          '@type': 'chatFolderName',
          'text': {'@type': 'formattedText', 'text': 'Folder $id'},
        },
        'icon': {'@type': 'chatFolderIcon', 'name': id == 7 ? 'Cat' : 'Home'},
      };
    }
    if (request['@type'] == 'getRecommendedChatFolders') {
      return {'@type': 'chatFolders', 'chat_folders': <Object>[]};
    }
    return {'@type': 'ok'};
  },
);

Future<StreamController<Map<String, dynamic>>> pumpSettings(
  WidgetTester tester, {
  required ThemeController theme,
}) async {
  final updates = StreamController<Map<String, dynamic>>.broadcast();
  await tester.pumpWidget(
    ChangeNotifierProvider<ThemeController>.value(
      value: theme,
      child: MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: const [AppLocalizations.delegate],
        supportedLocales: AppLocalizations.supportedLocales,
        theme: ThemeData(extensions: [AppColors.light]),
        home: ChatFolderManagementView(
          service: settingsService(),
          updates: updates.stream,
        ),
      ),
    ),
  );
  await tester.pump();
  updates.add({
    '@type': 'updateChatFolders',
    'chat_folders': [
      {'id': 7, 'title': 'Folder 7'},
      {'id': 8, 'title': 'Folder 8'},
    ],
    'main_chat_list_position': 0,
  });
  await tester.pumpAndSettle();
  return updates;
}

void main() {
  tearDown(() {
    LocalPremium.shared.setEnabled(false);
    LocalFolderOrderStore.shared.clearForTesting();
  });

  test('a locked main list cannot be moved by a folder drop', () {
    final entries = [null, folderRecord(7, 'A'), folderRecord(8, 'B')];

    final locked = reorderFolderEntries(entries, 2, 0, moveMainList: false);
    expect(locked.folders.map((folder) => folder.id), [8, 7]);
    expect(locked.mainChatListPosition, 0);

    final free = reorderFolderEntries(entries, 2, 0);
    expect(free.folders.map((folder) => folder.id), [8, 7]);
    expect(free.mainChatListPosition, 1);
  });

  testWidgets('a long folder order sheet scrolls from the row body', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1170, 2100);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);

    final folders = [
      for (var id = 1; id <= 24; id++) folderRecord(id, 'Folder $id'),
    ];
    await pumpSheet(tester, folders);

    expect(find.text('Folder 24'), findsNothing);
    // The row body must belong to the scroll view, not to a drag listener;
    // dragging it used to start a reorder instead of scrolling.
    expect(
      find.descendant(
        of: find.byType(ReorderableDragStartListener),
        matching: find.text('Folder 1'),
      ),
      findsNothing,
      reason: 'only the grip may start a reorder',
    );

    await tester.drag(
      find.byKey(const ValueKey('chat-folder-order-main')),
      const Offset(0, -1200),
    );
    await tester.pumpAndSettle();

    expect(find.text('Folder 24'), findsOneWidget);
  });

  testWidgets('the All row is draggable for every account', (tester) async {
    await pumpSheet(tester, [folderRecord(7, 'Business')]);

    final mainRow = find.byKey(const ValueKey('chat-folder-order-main'));
    expect(
      find.descendant(
        of: mainRow,
        matching: find.byType(ReorderableDragStartListener),
      ),
      findsOneWidget,
      reason: 'no Premium and no local switch: All chats still moves',
    );
    expect(
      find.descendant(
        of: mainRow,
        matching: find.byWidgetPredicate(
          (widget) => widget is AppIcon && widget.icon == HeroAppIcons.lock,
        ),
      ),
      findsNothing,
    );
    // Real folders keep their grip too.
    expect(find.byType(ReorderableDragStartListener), findsNWidgets(2));
  });

  testWidgets('a device-local main list saves position 0 to the server', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1170, 1600);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);

    final sent = <Map<String, dynamic>>[];
    final positions = <int>[];
    await pumpSheet(
      tester,
      [folderRecord(7, 'Alpha'), folderRecord(8, 'Beta')],
      saveMainListOnServer: false,
      onMainListPositionSaved: positions.add,
      service: recordingService(sent),
    );

    final grip = find.byKey(const ValueKey('chat-folder-order-grip-8'));
    final gesture = await tester.startGesture(tester.getCenter(grip));
    await tester.pump();
    for (var step = 0; step < 12; step++) {
      await gesture.moveBy(const Offset(0, -10));
      await tester.pump(const Duration(milliseconds: 20));
    }
    await gesture.up();
    await tester.pumpAndSettle();

    final reorder = sent.lastWhere(
      (request) => request['@type'] == 'reorderChatFolders',
    );
    expect(reorder['chat_folder_ids'], [8, 7]);
    // TDLib rejects/clamps a non-zero position for a non-Premium account, so
    // the server call keeps All first...
    expect(reorder['main_chat_list_position'], 0);
    // ...and the local position is what actually moved the tab.
    expect(positions, isNotEmpty);
    expect(positions.last, 1);
    expect(find.text('All chats'), findsOneWidget);
    expect(find.text('Beta'), findsOneWidget);
    expect(find.text('Alpha'), findsOneWidget);
  });

  testWidgets('an unlocked All row reports the position it was dropped at', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1170, 1600);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);

    final positions = <int>[];
    await pumpSheet(tester, [
      folderRecord(7, 'Alpha'),
      folderRecord(8, 'Beta'),
    ], onMainListPositionSaved: positions.add);

    final grip = find.byKey(const ValueKey('chat-folder-order-grip-main'));
    final gesture = await tester.startGesture(tester.getCenter(grip));
    await tester.pump();
    for (var step = 0; step < 12; step++) {
      await gesture.moveBy(const Offset(0, 10));
      await tester.pump(const Duration(milliseconds: 20));
    }
    await gesture.up();
    await tester.pumpAndSettle();

    expect(positions, isNotEmpty);
    expect(positions.last, greaterThan(0));
  });

  testWidgets('the order sheet draws each folder\'s own icon', (tester) async {
    await pumpSheet(tester, [
      folderRecord(7, 'Business', icon: 'Cat'),
      folderRecord(8, 'Home', icon: 'Home'),
    ]);

    final names = tester
        .widgetList<ChatFolderIcon>(find.byType(ChatFolderIcon))
        .map((icon) => icon.name)
        .toList();
    expect(names, ['All', 'Cat', 'Home']);
  });

  test('the moved All position stays on the device without Premium', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    LocalFolderOrderStore.shared.initialize(prefs);
    LocalFolderOrderStore.shared.clearForTesting();

    final model = ChatListViewModel();
    addTearDown(model.dispose);
    model.meId = 42;
    // A non-Premium account is the one whose position TDLib clamps to 0.
    model.serverPremium = false;
    final update = {
      '@type': 'updateChatFolders',
      'chat_folders': [
        {'id': 7, 'title': 'A'},
        {'id': 8, 'title': 'B'},
      ],
      'main_chat_list_position': 0,
    };
    model.applyUpdateForTesting(update);
    expect(model.filters.map((filter) => filter.folderId), [null, 7, 8]);

    await LocalFolderOrderStore.shared.setPosition(42, 2);
    model.applyUpdateForTesting(update);
    expect(model.filters.map((filter) => filter.folderId), [7, 8, null]);
    // The first tab — now a folder, not All — is what a fresh list opens on.
    expect(model.selectedFilter.folderId, isNull);
    final fresh = ChatListViewModel(selectFirstFilterOnLoad: true);
    addTearDown(fresh.dispose);
    fresh.meId = 42;
    fresh.serverPremium = false;
    fresh.applyUpdateForTesting(update);
    expect(fresh.filters.map((filter) => filter.folderId), [7, 8, null]);
    expect(fresh.selectedFilter.folderId, 7);

    // A server-Premium account keeps Telegram's own position instead of a
    // stale device copy.
    model.serverPremium = true;
    model.applyUpdateForTesting(update);
    expect(model.filters.map((filter) => filter.folderId), [null, 7, 8]);
  });

  testWidgets('settings rows draw each folder\'s own icon', (tester) async {
    tester.view.physicalSize = const Size(1170, 2532);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);

    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final theme = ThemeController(prefs);
    addTearDown(theme.dispose);
    final updates = await pumpSettings(tester, theme: theme);
    addTearDown(updates.close);

    final names = tester
        .widgetList<ChatFolderIcon>(find.byType(ChatFolderIcon))
        .map((icon) => icon.name)
        .toList();
    expect(names, ['Cat', 'Home']);

    // Every account can drag the main-list row; no Premium gate remains.
    final mainRow = find.byKey(const ValueKey('folder-main-list'));
    expect(
      find.descendant(
        of: mainRow,
        matching: find.byType(ReorderableDragStartListener),
      ),
      findsOneWidget,
    );
  });

  testWidgets('settings keeps the All row editable without local premium', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1170, 2532);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);

    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final theme = ThemeController(prefs);
    addTearDown(theme.dispose);
    final updates = await pumpSettings(tester, theme: theme);
    addTearDown(updates.close);

    final mainRow = find.byKey(const ValueKey('folder-main-list'));
    expect(
      find.descendant(
        of: mainRow,
        matching: find.byType(ReorderableDragStartListener),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: mainRow,
        matching: find.byWidgetPredicate(
          (widget) => widget is AppIcon && widget.icon == HeroAppIcons.lock,
        ),
      ),
      findsNothing,
    );
  });

  testWidgets('the chosen folder survives a rebuilt chat list', (tester) async {
    // The Messages tab's shell swaps between a compact stack and the split
    // one when a conversation is open, which rebuilds ChatListView (and its
    // model). The folder the reader picked must come back with it.
    SharedPreferences.setMockInitialValues(const {});
    final prefs = await SharedPreferences.getInstance();
    LocalPremium.shared.initialize(prefs);
    LocalFolderOrderStore.shared.initialize(prefs);

    final update = {
      '@type': 'updateChatFolders',
      'chat_folders': [
        {'id': 7, 'title': 'A'},
        {'id': 8, 'title': 'B'},
      ],
      'main_chat_list_position': 0,
    };

    final first = ChatListViewModel(selectFirstFilterOnLoad: true);
    first.applyUpdateForTesting(update);
    expect(first.selectedFilter.isAll, isTrue);
    first.selectFilter(first.filters.firstWhere((f) => f.folderId == 8));
    // Let the preference write land.
    await tester.pump();

    final rebuilt = ChatListViewModel(selectFirstFilterOnLoad: true);
    await rebuilt.restoreRememberedFolderForTesting();
    await tester.pump();
    rebuilt.applyUpdateForTesting(update);
    await tester.pump(const Duration(seconds: 1));
    expect(rebuilt.selectedFilter.folderId, 8);
    rebuilt.dispose();
    first.dispose();
  });
}
