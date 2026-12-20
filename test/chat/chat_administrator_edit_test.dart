import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mithka/chat/admin/chat_administrator_edit_view.dart';
import 'package:mithka/l10n/app_localizations.dart';
import 'package:mithka/settings/profile_account/edit_field_view.dart';
import 'package:mithka/tdlib/td_client.dart';
import 'package:mithka/theme/app_theme.dart';
import 'package:mithka/theme/theme_controller.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final savedStatuses = <Map<String, dynamic>>[];
  Map<String, dynamic>? existingRights;
  var meId = 33;
  String? memberTag;

  setUpAll(() {
    TdClient.shared.configureProxy(
      TdClientProxyTransport(
        accountSlot: 0,
        query: (request) async {
          switch (request['@type']) {
            case 'getMe':
              return {'@type': 'user', 'id': meId};
            case 'getChatMember':
              return {
                '@type': 'chatMember',
                'member_id': {'@type': 'messageSenderUser', 'user_id': 42},
                'tag': memberTag ?? '',
                'status': {
                  '@type': 'chatMemberStatusAdministrator',
                  'can_be_edited': true,
                  'rights': {'@type': 'chatAdministratorRights'},
                },
              };
            case 'setChatMemberStatus':
              savedStatuses.add(request['status'] as Map<String, dynamic>);
              return {'@type': 'ok'};
            default:
              return {'@type': 'ok'};
          }
        },
        send: (_) async {},
        updates: const Stream<Map<String, dynamic>>.empty(),
      ),
    );
  });

  tearDownAll(TdClient.shared.closeProxy);

  setUp(() {
    meId = 33;
    memberTag = null;
  });

  Future<void> pumpEditor(
    WidgetTester tester, {
    Map<String, dynamic>? status,
    bool canEdit = true,
    int userId = 42,
  }) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final theme = ThemeController(prefs);
    addTearDown(theme.dispose);

    await tester.pumpWidget(
      ChangeNotifierProvider<ThemeController>.value(
        value: theme,
        child: MaterialApp(
          theme: ThemeData(extensions: [AppColors.light]),
          locale: const Locale('en'),
          localizationsDelegates: const [
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          supportedLocales: AppLocalizations.supportedLocales,
          home: ChatAdministratorEditView(
            chatId: 10,
            userId: userId,
            name: 'Admin',
            status: status,
            canEdit: canEdit,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('saving preserves an existing welcome-messages right', (
    tester,
  ) async {
    existingRights = {
      '@type': 'chatAdministratorRights',
      'can_manage_chat': true,
      'can_send_welcome_messages': true,
    };
    savedStatuses.clear();
    await pumpEditor(
      tester,
      status: {
        '@type': 'chatMemberStatusAdministrator',
        'custom_title': '',
        'rights': existingRights,
      },
    );

    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    expect(savedStatuses, hasLength(1));
    final rights = savedStatuses.single['rights'] as Map<String, dynamic>;
    expect(rights['can_send_welcome_messages'], isTrue);
  });

  testWidgets('saving a fresh admin includes the welcome-messages switch', (
    tester,
  ) async {
    savedStatuses.clear();
    await pumpEditor(tester, status: {'@type': 'chatMemberStatusMember'});

    expect(find.text('Send Welcome Messages'), findsOneWidget);

    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    expect(savedStatuses, hasLength(1));
    final rights = savedStatuses.single['rights'] as Map<String, dynamic>;
    expect(rights.containsKey('can_send_welcome_messages'), isTrue);
    expect(rights['can_send_welcome_messages'], isFalse);
  });

  testWidgets('an admin without canEdit can still set their own title', (
    tester,
  ) async {
    meId = 42; // editing yourself
    savedStatuses.clear();
    await pumpEditor(
      tester,
      canEdit: false,
      status: {
        '@type': 'chatMemberStatusAdministrator',
        'custom_title': '',
        'can_be_edited': false,
        'rights': {
          '@type': 'chatAdministratorRights',
          'can_manage_chat': true,
          'can_send_welcome_messages': true,
        },
      },
    );

    // The save action and the title row stay available for self even though
    // canEdit (can_promote_members) is false.
    expect(find.text('Save'), findsOneWidget);
    await tester.tap(find.text('Set Name Tag'));
    await tester.pumpAndSettle();
    expect(find.byType(EditFieldView), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'Boss');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    // Back on the editor with the new title; save it.
    expect(find.text('Boss'), findsOneWidget);
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    expect(savedStatuses, hasLength(1));
    final status = savedStatuses.single;
    expect(status['custom_title'], 'Boss');
    // Existing rights are preserved, not reset.
    final rights = status['rights'] as Map<String, dynamic>;
    expect(rights['can_manage_chat'], isTrue);
    expect(rights['can_send_welcome_messages'], isTrue);
    // A title-only change keeps the member's existing editability.
    expect(status['can_be_edited'], isFalse);
  });

  testWidgets('editing another member without canEdit stays locked', (
    tester,
  ) async {
    meId = 33; // not the member being edited
    savedStatuses.clear();
    await pumpEditor(
      tester,
      canEdit: false,
      status: {
        '@type': 'chatMemberStatusAdministrator',
        'custom_title': '',
        'rights': {'@type': 'chatAdministratorRights', 'can_manage_chat': true},
      },
    );

    expect(find.text('Save'), findsNothing);
    await tester.tap(find.text('Set Name Tag'));
    await tester.pumpAndSettle();
    expect(find.byType(EditFieldView), findsNothing);
    expect(savedStatuses, isEmpty);
  });

  // --- Existing-title preview (pinned TDLib 1.8.71) -----------------------
  // chatMemberStatusAdministrator has no custom_title field in 1.8.71; the
  // title lives in chatMember.tag. The editor must prefill from the
  // authoritative member object when the passed status lacks it.

  testWidgets('prefills a custom title carried by the passed status', (
    tester,
  ) async {
    await pumpEditor(
      tester,
      status: {
        '@type': 'chatMemberStatusAdministrator',
        'custom_title': 'Boss',
        'rights': {'@type': 'chatAdministratorRights'},
      },
    );
    expect(find.text('Boss'), findsOneWidget);
    expect(find.text('Not set'), findsNothing);
  });

  testWidgets(
    'prefills the title from the member tag when the status lacks it',
    (tester) async {
      memberTag = 'Chief';
      await pumpEditor(
        tester,
        status: {
          '@type': 'chatMemberStatusAdministrator',
          'can_be_edited': true,
          'rights': {'@type': 'chatAdministratorRights'},
        },
      );
      expect(find.text('Chief'), findsOneWidget);
      expect(find.text('Not set'), findsNothing);
    },
  );

  testWidgets('the title edit field opens prefilled from the member tag', (
    tester,
  ) async {
    memberTag = 'Chief';
    await pumpEditor(
      tester,
      status: {
        '@type': 'chatMemberStatusAdministrator',
        'can_be_edited': true,
        'rights': {'@type': 'chatAdministratorRights'},
      },
    );
    await tester.tap(find.text('Set Name Tag'));
    await tester.pumpAndSettle();
    expect(find.byType(EditFieldView), findsOneWidget);
    expect(find.text('Chief'), findsOneWidget);
  });
}
