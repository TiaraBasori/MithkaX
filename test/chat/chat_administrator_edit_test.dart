import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mithka/chat/admin/chat_administrator_edit_view.dart';
import 'package:mithka/components/ui_components.dart';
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
  final savedTags = <Map<String, dynamic>>[];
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
            case 'setChatMemberTag':
              savedTags.add(Map<String, dynamic>.of(request));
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
    savedStatuses.clear();
    savedTags.clear();
  });

  Future<void> pumpEditor(
    WidgetTester tester, {
    Map<String, dynamic>? status,
    bool canEdit = true,
    bool canManageTags = false,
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
            canManageTags: canManageTags,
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

    expect(find.text('Send welcome messages'), findsOneWidget);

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
    await tester.tap(find.text('Member tag'));
    await tester.pumpAndSettle();
    expect(find.byType(EditFieldView), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'Boss');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    // Back on the editor with the new title; save it.
    expect(find.text('Boss'), findsOneWidget);
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    // A self retitle persists only the tag (setChatMemberTag in TDLib
    // 1.8.71); it never sends setChatMemberStatus, so the member's rights
    // and editability are left untouched.
    expect(savedStatuses, isEmpty);
    expect(savedTags, hasLength(1));
    expect(savedTags.single['user_id'], 42);
    expect(savedTags.single['tag'], 'Boss');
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
    // No nameplate surface: the title row is absent for a non-self actor
    // without can_manage_tags, so nothing opens the title editor.
    expect(find.text('Member tag'), findsNothing);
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
      canManageTags: true,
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
        canManageTags: true,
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
      canManageTags: true,
      status: {
        '@type': 'chatMemberStatusAdministrator',
        'can_be_edited': true,
        'rights': {'@type': 'chatAdministratorRights'},
      },
    );
    await tester.tap(find.text('Member tag'));
    await tester.pumpAndSettle();
    expect(find.byType(EditFieldView), findsOneWidget);
    expect(find.text('Chief'), findsOneWidget);
  });

  // --- Title persistence (pinned TDLib 1.8.71) ----------------------------
  // The admin custom title is a member tag: setChatMemberTag persists it
  // (can_manage_tags for others, self always). setChatMemberStatus carries
  // only the rights and must not include the ignored custom_title field.

  testWidgets(
    'saving a changed title calls setChatMemberTag with the new tag',
    (tester) async {
      memberTag = 'Old';
      await pumpEditor(
        tester,
        canEdit: false,
        canManageTags: true,
        status: {
          '@type': 'chatMemberStatusAdministrator',
          'can_be_edited': true,
          'rights': {'@type': 'chatAdministratorRights'},
        },
      );
      await tester.tap(find.text('Member tag'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'New');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();

      expect(savedTags, hasLength(1));
      expect(savedTags.single['user_id'], 42);
      expect(savedTags.single['tag'], 'New');
      // No rights edit rights -> no setChatMemberStatus.
      expect(savedStatuses, isEmpty);
    },
  );

  testWidgets('rights save calls setChatMemberStatus without custom_title', (
    tester,
  ) async {
    await pumpEditor(
      tester,
      status: {
        '@type': 'chatMemberStatusAdministrator',
        'rights': {'@type': 'chatAdministratorRights', 'can_manage_chat': true},
      },
    );
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    expect(savedStatuses, hasLength(1));
    expect(savedStatuses.single.containsKey('custom_title'), isFalse);
    expect(savedStatuses.single['rights'], isA<Map<String, dynamic>>());
    // Title unchanged -> no tag mutation.
    expect(savedTags, isEmpty);
  });

  testWidgets(
    'canEdit without canManageTags cannot edit the title and saves no tag',
    (tester) async {
      meId = 33; // not self
      await pumpEditor(
        tester,
        status: {
          '@type': 'chatMemberStatusAdministrator',
          'can_be_edited': true,
          'rights': {'@type': 'chatAdministratorRights'},
        },
      );
      // The nameplate row is absent (can_promote_members gates rights only);
      // nothing opens the title editor for another member's tag.
      expect(find.byType(SettingsRow), findsNothing);
      expect(find.text('Member tag'), findsNothing);
      expect(find.byType(EditFieldView), findsNothing);

      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(savedStatuses, hasLength(1));
      expect(savedTags, isEmpty);
    },
  );

  testWidgets(
    'an actor with canEdit but no canManageTags cannot retitle another admin',
    (tester) async {
      // Report (4): an admin with can_promote_members (canEdit) but without
      // can_manage_tags opens another admin from the administrators list and
      // the nameplate must stay locked — can_promote_members gates the rights
      // switches only, never the tag. Helper defaults: canEdit=true,
      // canManageTags=false, meId=33 (not self).
      meId = 33; // not the member being edited
      await pumpEditor(
        tester,
        status: {
          '@type': 'chatMemberStatusAdministrator',
          'can_be_edited': true,
          'rights': {'@type': 'chatAdministratorRights'},
        },
      );

      // The nameplate row is absent: can_promote_members gates the rights
      // switches only, never the tag, so a promote-only actor reaches no
      // nameplate surface for another member.
      expect(find.byType(SettingsRow), findsNothing);
      expect(find.text('Member tag'), findsNothing);
      expect(find.byType(EditFieldView), findsNothing);

      // Saving persists the rights only; no setChatMemberTag is ever sent for
      // the other user's nameplate.
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(savedStatuses, hasLength(1));
      expect(savedTags, isEmpty);
    },
  );

  testWidgets('saving rights and a changed title sends both mutations', (
    tester,
  ) async {
    memberTag = 'Old';
    await pumpEditor(
      tester,
      canManageTags: true,
      status: {
        '@type': 'chatMemberStatusAdministrator',
        'can_be_edited': true,
        'rights': {'@type': 'chatAdministratorRights'},
      },
    );
    await tester.tap(find.text('Member tag'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'New');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    expect(savedStatuses, hasLength(1));
    expect(savedStatuses.single.containsKey('custom_title'), isFalse);
    expect(savedTags, hasLength(1));
    expect(savedTags.single['tag'], 'New');
  });
}
