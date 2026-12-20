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
import 'package:flutter/material.dart';
import 'package:proxypin/l10n/app_localizations.dart';
import 'package:proxypin/ui/component/model/search_model.dart';
import 'package:proxypin/ui/component/search_condition.dart';

import '../../component/traffic_search.dart';

class MobileSearch extends TrafficSearch {
  final bool showSearch;

  const MobileSearch({super.key, super.onSearch, super.config, this.showSearch = false});

  @override
  State<StatefulWidget> createState() {
    return MobileSearchState();
  }
}

class MobileSearchState extends TrafficSearchState<MobileSearch> {
  @override
  void initState() {
    super.initState();

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && widget.showSearch) {
        showSearch();
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
        padding: const EdgeInsets.only(left: 0),
        child: TextFormField(
            controller: keywordController,
            textAlignVertical: TextAlignVertical.center,
            cursorHeight: 20,
            keyboardType: TextInputType.url,
            textInputAction: TextInputAction.search,
            onTapOutside: (event) => FocusManager.instance.primaryFocus?.unfocus(),
            onChanged: changeKeyword,
            onFieldSubmitted: (val) {
              final kw = val.trim();
              if (kw.isNotEmpty) widget.config?.addSearchHistory(kw);
              submitSearch();
            },
            decoration: InputDecoration(
                border: InputBorder.none,
                prefixIcon: InkWell(
                    onTap: showSearch,
                    child: Icon(Icons.search, color: searched ? Colors.green : Theme.of(context).colorScheme.primary)),
                hintText: 'Search',
                suffixIcon: keywordController.text.isEmpty
                    ? null
                    : Tooltip(
                        message: AppLocalizations.of(context)!.clear,
                        child: InkWell(
                            onTap: _clearKeyword,
                            borderRadius: BorderRadius.circular(16),
                            child: SizedBox(
                                width: 32,
                                height: 40,
                                child: Icon(Icons.clear,
                                    size: 14,
                                    color: Theme.of(context).colorScheme.onSurfaceVariant.withValues(alpha: 0.7))))),
                suffixIconConstraints: const BoxConstraints.tightFor(width: 32, height: 40))));
  }

  void _clearKeyword() {
    applySearch(searchModel..keyword = '');
  }

  @override
  void applySearch(SearchModel model) {
    final kw = (model.keyword ?? '').trim();
    if (kw.isNotEmpty) {
      widget.config?.addSearchHistory(kw);
    }
    super.applySearch(model);
  }

  void showSearch() {
    final history = List<String>.from(widget.config?.searchHistory ?? const []);
    showModalBottomSheet(
        shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(10))),
        isScrollControlled: true,
        useRootNavigator: true,
        context: context,
        builder: (sheetContext) {
          return Padding(
              padding: MediaQuery.of(sheetContext).viewInsets,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (history.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(15, 10, 15, 0),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                const Text('Recent Searches', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
                                const Spacer(),
                                TextButton(
                                  onPressed: () {
                                    widget.config?.clearSearchHistory();
                                    Navigator.pop(sheetContext);
                                  },
                                  child: const Text('Clear', style: TextStyle(fontSize: 11)),
                                ),
                              ],
                            ),
                            Wrap(
                              spacing: 6,
                              runSpacing: 4,
                              children: history
                                  .map((kw) => ActionChip(
                                        label: Text(kw, style: const TextStyle(fontSize: 11)),
                                        visualDensity: VisualDensity.compact,
                                        onPressed: () {
                                          Navigator.pop(sheetContext);
                                          applySearch(searchModel..keyword = kw);
                                        },
                                      ))
                                  .toList(),
                            ),
                          ],
                        ),
                      ),
                    Container(
                        constraints: const BoxConstraints(minHeight: 420, maxHeight: 480),
                        child: SearchConditions(
                          padding: const EdgeInsets.only(left: 15, right: 15, top: 10),
                          searchModel: searchModel,
                          onSearch: applySearch,
                        )),
                  ],
                ),
              ));
        });
  }
}
