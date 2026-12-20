import 'dart:async';

import 'package:flutter/material.dart';

import '../configuration.dart';
import 'model/search_model.dart';

abstract class TrafficSearch extends StatefulWidget {
  const TrafficSearch({super.key, this.onSearch, this.config});

  final ValueChanged<SearchModel>? onSearch;

  // Only the live traffic list supplies a config. History searches stay local.
  final AppConfiguration? config;
}

abstract class TrafficSearchState<T extends TrafficSearch> extends State<T> {
  late SearchModel searchModel;
  late final TextEditingController keywordController;
  Timer? _pending;
  AppLifecycleListener? _lifecycle;

  bool _hasAppliedSearch = false;

  /// Whether a search has been applied, or is being restored on startup.
  bool get hasAppliedSearch => _hasAppliedSearch;

  bool get searched => _hasAppliedSearch && searchModel.isNotEmpty;

  @override
  void initState() {
    super.initState();
    if (widget.config != null) {
      _lifecycle = AppLifecycleListener(
        onInactive: () {
          if (_pending != null) submitSearch();
        },
      );
    }
    searchModel = widget.config?.trafficSearch ?? SearchModel();
    keywordController = TextEditingController(text: searchModel.keyword);

    // Search memory is opt-in; disabled memory starts empty and unfiltered.
    _hasAppliedSearch = widget.config?.rememberSearch == true && searchModel.isNotEmpty;
    if (_hasAppliedSearch) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) widget.onSearch?.call(searchModel);
      });
    }
  }

  void changeKeyword(String value) {
    setState(() => searchModel.keyword = value);
    if (value.isEmpty) {
      submitSearch();
    } else {
      _pending?.cancel();
      _pending = Timer(const Duration(milliseconds: 500), submitSearch);
    }
  }

  void applySearch(SearchModel model) {
    setState(() {
      searchModel = model;
      keywordController.text = model.keyword ?? '';
    });
    submitSearch();
  }

  /// Apply the current keyword and filters immediately, e.g. on Enter.
  void submitSearch() {
    _pending?.cancel();
    _pending = null;
    _hasAppliedSearch = true;
    if (mounted) setState(() {});
    widget.config?.saveTrafficSearch(searchModel);
    widget.onSearch?.call(searchModel);
  }

  @override
  void dispose() {
    _lifecycle?.dispose();
    if (_pending != null) {
      _pending!.cancel();
      widget.config?.saveTrafficSearch(searchModel);
    }
    keywordController.dispose();
    super.dispose();
  }
}
