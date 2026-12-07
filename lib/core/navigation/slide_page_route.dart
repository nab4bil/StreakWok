import 'package:flutter/material.dart';

/// Shared slide transition helpers used across routes and intra-screen switchers.
class SlidePageTransitions {
  static const Duration defaultDuration = Duration(milliseconds: 280);

  /// Builds a horizontal slide transition for route pushes and replacements.
  static Widget buildRouteTransition({
    required Animation<double> animation,
    required Animation<double> secondaryAnimation,
    required Widget child,
    bool slideFromLeft = false,
  }) {
    final primaryCurve = CurvedAnimation(
      parent: animation,
      curve: Curves.easeOutCubic,
      reverseCurve: Curves.easeInCubic,
    );
    final incomingOffset = Tween<Offset>(
      begin: Offset(slideFromLeft ? -1.0 : 1.0, 0.0),
      end: Offset.zero,
    ).animate(primaryCurve);

    final secondaryCurve = CurvedAnimation(
      parent: secondaryAnimation,
      curve: Curves.easeOutCubic,
      reverseCurve: Curves.easeInCubic,
    );
    final outgoingOffset = Tween<Offset>(
      begin: Offset.zero,
      end: Offset(slideFromLeft ? 0.3 : -0.3, 0.0),
    ).animate(secondaryCurve);

    return SlideTransition(
      position: outgoingOffset,
      child: SlideTransition(
        position: incomingOffset,
        child: child,
      ),
    );
  }

  /// Builds a directional horizontal slide transition for AnimatedSwitcher views.
  static Widget buildDirectionalSwitcherTransition({
    required Widget child,
    required Animation<double> animation,
    required Key activeKey,
    bool forward = true,
  }) {
    final isIncoming = child.key == activeKey;
    final double beginDx;
    if (forward) {
      beginDx = isIncoming ? 1.0 : -1.0;
    } else {
      beginDx = isIncoming ? -1.0 : 1.0;
    }

    final curved = CurvedAnimation(
      parent: animation,
      curve: Curves.easeOutCubic,
      reverseCurve: Curves.easeInCubic,
    );

    return SlideTransition(
      position: Tween<Offset>(
        begin: Offset(beginDx, 0.0),
        end: Offset.zero,
      ).animate(curved),
      child: child,
    );
  }
}

/// PageTransitionsBuilder applying consistent horizontal slide transitions app-wide.
class SlidePageTransitionsBuilder extends PageTransitionsBuilder {
  const SlidePageTransitionsBuilder();

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    return SlidePageTransitions.buildRouteTransition(
      animation: animation,
      secondaryAnimation: secondaryAnimation,
      child: child,
    );
  }
}

/// Explicit PageRouteBuilder with horizontal slide animation for push/replace/pop.
class SlidePageRoute<T> extends PageRouteBuilder<T> {
  SlidePageRoute({
    required WidgetBuilder builder,
    bool slideFromLeft = false,
    Duration duration = SlidePageTransitions.defaultDuration,
    super.settings,
  }) : super(
          transitionDuration: duration,
          reverseTransitionDuration: duration,
          pageBuilder: (context, animation, secondaryAnimation) =>
              builder(context),
          transitionsBuilder: (context, animation, secondaryAnimation, child) {
            return SlidePageTransitions.buildRouteTransition(
              animation: animation,
              secondaryAnimation: secondaryAnimation,
              slideFromLeft: slideFromLeft,
              child: child,
            );
          },
        );
}
