import 'package:flutter_test/flutter_test.dart';
import 'package:mithka/settings/privacy_security/keyword_blocker.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late SharedPreferences prefs;
  late KeywordBlocker blocker;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    blocker = KeywordBlocker.shared;
    blocker.initialize(prefs);
    blocker.setPackRules(const []);
  });

  test('setPackRules does not pollute the manual keywords', () {
    blocker.add('manualword');
    blocker.setPackRules(['re:packpattern', 'plainpack']);

    expect(blocker.keywords, ['manualword']);
    expect(
      prefs.getStringList('spamBlockKeywords'),
      ['manualword'],
      reason: 'pack rules must never be persisted as manual keywords',
    );
    expect(blocker.packRules, ['re:packpattern', 'plainpack']);
  });

  test('matches with pack regex rules (case-insensitive)', () {
    blocker.setPackRules(['re:vpn']);
    expect(blocker.matches('buy VPN now'), isTrue);
    expect(blocker.matches('a vpn offer'), isTrue);
    expect(blocker.matches('hello world'), isFalse);
  });

  test('matches with plain pack keywords (case-folded)', () {
    blocker.setPackRules(['spamword']);
    expect(blocker.matches('this is SPAMWORD'), isTrue);
    expect(blocker.matches('nothing here'), isFalse);
  });

  test('manual and pack rules both match independently', () {
    blocker.add('manualword');
    blocker.setPackRules(['re:packpattern']);
    expect(blocker.matches('a manualword here'), isTrue);
    expect(blocker.matches('a packpattern here'), isTrue);
    expect(blocker.matches('neither'), isFalse);
  });

  test('hasTextRules and isEnabled account for pack rules', () {
    expect(blocker.hasTextRules, isFalse);
    expect(blocker.isEnabled, isFalse);
    blocker.setPackRules(['re:x']);
    expect(blocker.hasTextRules, isTrue);
    expect(blocker.isEnabled, isTrue);
    blocker.setPackRules(const []);
    expect(blocker.hasTextRules, isFalse);
    expect(blocker.isEnabled, isFalse);
  });

  test('an invalid pack regex is silently dropped, valid ones still match', () {
    blocker.setPackRules(['re:[invalid', 're:good']);
    expect(blocker.matches('a good message'), isTrue);
    expect(blocker.matches('unrelated'), isFalse);
  });

  test('clearing pack rules stops matching them but keeps manual rules', () {
    blocker.add('manualword');
    blocker.setPackRules(['re:packpattern']);
    blocker.setPackRules(const []);
    expect(blocker.matches('a packpattern here'), isFalse);
    expect(blocker.matches('a manualword here'), isTrue);
  });
}
