//
//  unread_badge_drag_test.dart
//
//  The unread pill is dragged in any direction, and the drag belongs to the
//  pill: the list underneath must not scroll while it happens. A tap still
//  reaches the row.
//

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mithka/components/ui_components.dart';

Widget _host(Widget child, {ScrollController? controller}) {
  return MaterialApp(
    home: Scaffold(
      body: ListView(
        controller: controller,
        children: [
          const SizedBox(height: 120),
          SizedBox(height: 80, child: Center(child: child)),
          const SizedBox(height: 2000),
        ],
      ),
    ),
  );
}

void main() {
  testWidgets('a vertical drag clears instead of scrolling the list', (
    tester,
  ) async {
    var cleared = 0;
    final controller = ScrollController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      _host(
        UnreadBadge(count: 3, label: '3', onClear: () => cleared++),
        controller: controller,
      ),
    );
    final center = tester.getCenter(find.byType(UnreadBadge));
    await tester.dragFrom(center, const Offset(0, -70));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(cleared, 1);
    expect(controller.offset, 0);
  });

  testWidgets('a diagonal drag still belongs to the badge', (tester) async {
    var cleared = 0;
    final controller = ScrollController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      _host(
        UnreadBadge(count: 4, label: '4', onClear: () => cleared++),
        controller: controller,
      ),
    );
    final center = tester.getCenter(find.byType(UnreadBadge));
    await tester.dragFrom(center, const Offset(-50, -40));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(cleared, 1);
    expect(controller.offset, 0);
  });

  testWidgets('a short drag does not clear', (tester) async {
    var cleared = 0;
    await tester.pumpWidget(
      _host(UnreadBadge(count: 3, label: '3', onClear: () => cleared++)),
    );
    final center = tester.getCenter(find.byType(UnreadBadge));
    await tester.dragFrom(center, const Offset(0, -10));
    await tester.pump();
    expect(cleared, 0);
  });
}
