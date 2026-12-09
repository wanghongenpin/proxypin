/*
 * Copyright 2023 Hongen Wang All rights reserved.
 *
 * Licensed under the Apache License, Version 2.0 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *      https://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 */

import 'dart:async';

import 'package:flutter/material.dart';

/// Coordinates lower-pane editor focus state between a rule edit screen's AppBar and [MobileRuleEditorLayout].
class MobileRuleEditorController {
  final ValueNotifier<bool> lowerFocused = ValueNotifier<bool>(false);

  void setLowerFocused(bool focused) {
    if (lowerFocused.value == focused) return;
    lowerFocused.value = focused;
  }

  /// Unfocuses any active editor and restores the top rule header.
  void resetFocus() {
    FocusManager.instance.primaryFocus?.unfocus();
    lowerFocused.value = false;
  }

  void dispose() {
    lowerFocused.dispose();
  }
}

/// Compact AppBar action shown while a lower-pane editor holds focus, giving iOS/Android users
/// a direct way to dismiss the soft keyboard and restore the rule header (e.g. in script editors without a TabBar).
class MobileRuleEditorHideKeyboardButton extends StatelessWidget {
  final MobileRuleEditorController controller;

  const MobileRuleEditorHideKeyboardButton({super.key, required this.controller});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: controller.lowerFocused,
      builder: (context, focused, _) {
        if (!focused) return const SizedBox.shrink();
        return IconButton(
          tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
          icon: const Icon(Icons.keyboard_hide_outlined, size: 20),
          onPressed: controller.resetFocus,
        );
      },
    );
  }
}

/// Shared layout for mobile Request Rewrite / Request Map / Rewrite Update rule editors.
///
/// - Avoids wrapping the lower editor in an outer scrollable during normal editing so inner editors
///   (like `CodeForge` or multi-line `TextFormField`) do not fight outer scroll positions when focused.
/// - Automatically switches to a scrollable layout on short viewports (landscape, split-screen,
///   large text scale, or when the keyboard is open on a header field) while preserving `FormState`,
///   focus, and editor state via state-owned [GlobalKey]s.
/// - Debounces transient zero `viewInsets.bottom` metrics (rotation, split-screen resize, IME switch)
///   using `View.maybeOf(context)` so focus and cursor position are not stolen mid-edit.
class MobileRuleEditorLayout extends StatefulWidget {
  final MobileRuleEditorController controller;
  final Widget header;
  final Widget body;
  final EdgeInsets expandedPadding;
  final EdgeInsets collapsedPadding;
  final double shortViewportThreshold;
  final double minBodyHeight;
  final Duration zeroInsetDebounce;

  const MobileRuleEditorLayout({
    super.key,
    required this.controller,
    required this.header,
    required this.body,
    this.expandedPadding = const EdgeInsets.all(15),
    this.collapsedPadding = const EdgeInsets.fromLTRB(15, 4, 15, 4),
    this.shortViewportThreshold = 420,
    this.minBodyHeight = 240,
    this.zeroInsetDebounce = const Duration(milliseconds: 180),
  });

  @override
  State<MobileRuleEditorLayout> createState() => _MobileRuleEditorLayoutState();
}

class _MobileRuleEditorLayoutState extends State<MobileRuleEditorLayout> with WidgetsBindingObserver {
  final GlobalKey _headerKey = GlobalKey();
  final GlobalKey _bodyKey = GlobalKey();

  bool _keyboardVisible = false;
  Timer? _zeroInsetTimer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_currentBottomInset() > 0) {
        _keyboardVisible = true;
      }
    });
  }

  @override
  void dispose() {
    _zeroInsetTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  double _currentBottomInset() {
    if (!mounted) return 0.0;
    final view = View.maybeOf(context);
    return view?.viewInsets.bottom ?? 0.0;
  }

  @override
  void didChangeMetrics() {
    super.didChangeMetrics();
    final bottomInset = _currentBottomInset();
    if (bottomInset > 0) {
      _zeroInsetTimer?.cancel();
      _zeroInsetTimer = null;
      _keyboardVisible = true;
      return;
    }

    if (_keyboardVisible) {
      _zeroInsetTimer?.cancel();
      _zeroInsetTimer = Timer(widget.zeroInsetDebounce, () {
        if (!mounted || _currentBottomInset() > 0) {
          return;
        }
        _keyboardVisible = false;
        if (widget.controller.lowerFocused.value) {
          widget.controller.resetFocus();
        }
      });
    }
  }

  void _handleLowerFocusChange(bool focused) {
    if (!mounted) return;
    widget.controller.setLowerFocused(focused);
  }

  @override
  Widget build(BuildContext context) {
    final headerSubtree = KeyedSubtree(key: _headerKey, child: widget.header);
    final bodySubtree = Focus(
      key: _bodyKey,
      canRequestFocus: false,
      skipTraversal: true,
      onFocusChange: _handleLowerFocusChange,
      child: widget.body,
    );

    return ValueListenableBuilder<bool>(
      valueListenable: widget.controller.lowerFocused,
      child: bodySubtree,
      builder: (context, isLowerFocused, bodyChild) {
        final padding = isLowerFocused ? widget.collapsedPadding : widget.expandedPadding;

        return LayoutBuilder(
          builder: (context, constraints) {
            final maxHeight = constraints.maxHeight;

            if (!isLowerFocused && maxHeight < widget.shortViewportThreshold) {
              return SingleChildScrollView(
                padding: padding,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    headerSubtree,
                    SizedBox(height: widget.minBodyHeight, child: bodyChild),
                  ],
                ),
              );
            }

            if (isLowerFocused && maxHeight < 150) {
              return SingleChildScrollView(
                padding: padding,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Visibility(visible: false, maintainState: true, child: headerSubtree),
                    SizedBox(height: 180, child: bodyChild),
                  ],
                ),
              );
            }

            return Padding(
              padding: padding,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Visibility(visible: !isLowerFocused, maintainState: true, child: headerSubtree),
                  Expanded(child: bodyChild!),
                ],
              ),
            );
          },
        );
      },
    );
  }
}
