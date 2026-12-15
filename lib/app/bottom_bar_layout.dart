import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// Scrollable roots use this as trailing content padding, never viewport
/// padding: rows can paint under the bar and still scroll fully above it.
class BottomBarInset extends InheritedWidget {
  const BottomBarInset({
    super.key,
    required this.bottom,
    this.footer = 0,
    required super.child,
  });

  /// Chrome painted OVER the body (the liquid-glass bar): scrollable roots
  /// add this as trailing content padding.
  final double bottom;

  /// The footer the body is laid out above (the classic bottom bar, plus the
  /// music player when it is docked). Modal sheets live in the root
  /// navigator's overlay, outside this tree, so they read it from the calling
  /// context to stay above the bar instead of covering it.
  final double footer;

  static double of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<BottomBarInset>()?.bottom ?? 0;

  static double footerOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<BottomBarInset>()?.footer ?? 0;

  @override
  bool updateShouldNotify(BottomBarInset oldWidget) =>
      bottom != oldWidget.bottom || footer != oldWidget.footer;
}

/// Preserves the body element when switching between reserved and overlay
/// chrome. Measures the whole footer, including an optional music player.
class BottomBarLayout extends StatefulWidget {
  const BottomBarLayout({
    super.key,
    required this.overlay,
    required this.body,
    required this.footer,
  });

  final bool overlay;
  final Widget body;
  final Widget footer;

  @override
  State<BottomBarLayout> createState() => _BottomBarLayoutState();
}

class _BottomBarLayoutState extends State<BottomBarLayout> {
  double _footerHeight = 0;

  @override
  Widget build(BuildContext context) => CustomMultiChildLayout(
    delegate: _BottomBarDelegate(overlay: widget.overlay),
    children: [
      LayoutId(
        id: _BottomBarPart.body,
        child: BottomBarInset(
          bottom: widget.overlay ? _footerHeight : 0,
          // The classic bar is a footer the body sits above; the glass bar is
          // an overlay, so its height already rides [bottom].
          footer: widget.overlay ? 0 : _footerHeight,
          child: widget.body,
        ),
      ),
      LayoutId(
        id: _BottomBarPart.footer,
        child: BottomBarInset(
          bottom: 0,
          footer: widget.overlay ? 0 : _footerHeight,
          child: _FooterMeasure(
            onHeight: (height) {
              if (mounted && height != _footerHeight) {
                setState(() => _footerHeight = height);
              }
            },
            child: widget.footer,
          ),
        ),
      ),
    ],
  );
}

enum _BottomBarPart { body, footer }

class _BottomBarDelegate extends MultiChildLayoutDelegate {
  _BottomBarDelegate({required this.overlay});
  final bool overlay;

  @override
  void performLayout(Size size) {
    final footer = layoutChild(
      _BottomBarPart.footer,
      BoxConstraints(
        minWidth: size.width,
        maxWidth: size.width,
        maxHeight: size.height,
      ),
    );
    layoutChild(
      _BottomBarPart.body,
      BoxConstraints.tight(
        Size(size.width, overlay ? size.height : size.height - footer.height),
      ),
    );
    positionChild(_BottomBarPart.body, Offset.zero);
    positionChild(
      _BottomBarPart.footer,
      Offset(0, size.height - footer.height),
    );
  }

  @override
  bool shouldRelayout(_BottomBarDelegate oldDelegate) =>
      overlay != oldDelegate.overlay;
}

class _FooterMeasure extends SingleChildRenderObjectWidget {
  const _FooterMeasure({required this.onHeight, required super.child});
  final ValueChanged<double> onHeight;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _FooterRender(onHeight);

  @override
  void updateRenderObject(BuildContext context, _FooterRender renderObject) {
    renderObject.onHeight = onHeight;
  }
}

class _FooterRender extends RenderProxyBox {
  _FooterRender(this.onHeight);
  ValueChanged<double> onHeight;
  double? _lastHeight;

  @override
  void performLayout() {
    super.performLayout();
    if (size.height == _lastHeight) return;
    _lastHeight = size.height;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (attached) onHeight(size.height);
    });
  }
}
