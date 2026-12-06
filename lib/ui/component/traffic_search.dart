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

  bool get searched => searchModel.isNotEmpty;

  @override
  void initState() {
    super.initState();
    if (widget.config != null) {
      _lifecycle = AppLifecycleListener(
        onInactive: () {
          if (_pending != null) _submit();
        },
      );
    }
    searchModel = widget.config?.trafficSearch ?? SearchModel.quick();
    keywordController = TextEditingController(text: searchModel.keyword);
    if (searched) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) widget.onSearch?.call(searchModel);
      });
    }
  }

  void changeKeyword(String value) {
    setState(() => searchModel.keyword = value);
    if (value.isEmpty) {
      _submit();
    } else {
      _pending ??= Timer(const Duration(milliseconds: 500), _submit);
    }
  }

  void applySearch(SearchModel model) {
    setState(() {
      searchModel = model;
      keywordController.text = model.keyword ?? '';
    });
    _submit();
  }

  void _submit() {
    _pending?.cancel();
    _pending = null;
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
