//
//  filter_rule_packs_view.dart
//
//  Settings page for the built-in ad filter: two downloadable rule packs
//  served from the @mithka_metadata channel — 规则包1 (targeted, recommended,
//  low risk) and 规则包2 (broad, medium risk). Both live in one card; each
//  row carries a switch that is OFF by default. Turning a pack on downloads
//  its rule file (with progress) and enables it; turning it off disables it.
//  Manual keywords live in KeywordBlockerView and stay separate from these
//  packs.
//

import 'dart:async';
import 'package:flutter/material.dart';
import '../../components/app_icons.dart';
import '../../components/toast.dart';
import '../../components/ui_components.dart';
import '../../l10n/app_localizations.dart';
import '../../media/media_metadata.dart';
import '../../theme/app_theme.dart';
import 'filter_rule_channel_source.dart';
import 'filter_rule_pack_store.dart';

class FilterRulePacksView extends StatefulWidget {
  const FilterRulePacksView({super.key});

  @override
  State<FilterRulePacksView> createState() => _FilterRulePacksViewState();
}

class _FilterRulePacksViewState extends State<FilterRulePacksView> {
  final _store = FilterRulePackStore.shared;
  String? _downloadingId;
  double? _progress;
  bool _refreshing = false;

  @override
  void initState() {
    super.initState();
    _store.addListener(_onChanged);
    if (!_store.catalogLoaded) {
      unawaited(_store.loadCatalog());
    }
  }

  @override
  void dispose() {
    _store.removeListener(_onChanged);
    super.dispose();
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _refresh() async {
    if (_refreshing) return;
    setState(() => _refreshing = true);
    await _store.loadCatalog(forceRefresh: true);
    if (mounted) setState(() => _refreshing = false);
  }

  Future<void> _toggle(FilterRulePack pack, bool value) async {
    if (_downloadingId != null) return;
    if (!value) {
      await _store.setPackEnabled(pack.id, false);
      return;
    }
    setState(() {
      _downloadingId = pack.id;
      _progress = null;
    });
    final ok = await _store.setPackEnabled(
      pack.id,
      true,
      onProgress: (progress) {
        if (!mounted || _downloadingId != pack.id) return;
        setState(() => _progress = progress);
      },
    );
    if (!mounted) return;
    setState(() {
      _downloadingId = null;
      _progress = null;
    });
    if (!ok) {
      showToast(
        context,
        AppStrings.t(AppStringKeys.filterRulePackDownloadFailed),
      );
    }
  }

  String _meta(FilterRulePack pack) =>
      AppStrings.t(AppStringKeys.filterRulePackMeta, {
        'value1': pack.count,
        'value2': _riskLabel(pack.risk),
        'value3': formatMediaByteSize(pack.sizeBytes ?? 0),
      });

  /// Known pack ids carry localized names; any other id keeps the channel's
  /// own name so a future catalog entry still reads.
  String _packName(FilterRulePack pack) => switch (pack.id) {
    'pack1' => AppStrings.t(AppStringKeys.filterRulePack1Name),
    'pack2' => AppStrings.t(AppStringKeys.filterRulePack2Name),
    _ => pack.name,
  };

  /// The catalog ships a risk CODE; the label is localized here. An unknown
  /// code falls back to the raw string instead of rendering a bare key.
  String _riskLabel(String risk) => switch (risk) {
    'low' => AppStrings.t(AppStringKeys.filterRuleRiskLow),
    'medium' => AppStrings.t(AppStringKeys.filterRuleRiskMedium),
    'high' => AppStrings.t(AppStringKeys.filterRuleRiskHigh),
    _ => risk,
  };

  @override
  Widget build(BuildContext context) {
    final packs = [..._store.packs]
      ..sort((a, b) {
        if (a.recommended != b.recommended) return a.recommended ? -1 : 1;
        return a.id.compareTo(b.id);
      });
    return SettingsPageScaffold(
      title: AppStrings.t(AppStringKeys.filterRulePacksTitle),
      onBack: () => Navigator.of(context).pop(),
      child: SettingsListView(
        children: [
          _refreshCard(),
          const SizedBox(height: AppSpacing.lg),
          if (!_store.catalogLoaded)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: AppSpacing.xxl),
              child: Center(child: AppActivityIndicator(size: 24)),
            )
          else if (packs.isEmpty)
            SettingsNote(
              text: _store.hasCatalogError
                  ? AppStringKeys.filterRulePacksLoadFailed
                  : AppStringKeys.filterRulePacksEmpty,
            )
          else ...[
            SettingsCard.rows(rows: [for (final pack in packs) _packRow(pack)]),
            const SettingsNote(text: AppStringKeys.filterRulePacksDescription),
          ],
        ],
      ),
    );
  }

  Widget _refreshCard() {
    return SettingsCard.rows(
      rows: [
        SettingsRow(
          title: AppStringKeys.filterRulePacksRefresh,
          leading: const SettingsLeadingIcon(icon: HeroAppIcons.arrowsRotate),
          showChevron: false,
          onTap: _refreshing ? null : _refresh,
          trailing: _refreshing
              ? const SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : null,
        ),
      ],
    );
  }

  Widget _packRow(FilterRulePack pack) {
    final name = _packName(pack);
    final title = pack.recommended
        ? '$name · ${AppStrings.t(AppStringKeys.filterRulePackRecommended)}'
        : name;
    final meta = _meta(pack);
    if (_downloadingId == pack.id) {
      return SettingsRow(
        title: title,
        subtitle: meta,
        showChevron: false,
        trailing: SizedBox(
          width: 22,
          height: 22,
          child: CircularProgressIndicator(strokeWidth: 2, value: _progress),
        ),
      );
    }
    return SettingsSwitchRow(
      title: title,
      subtitle: meta,
      value: _store.isEnabled(pack.id),
      onChanged: (value) => _toggle(pack, value),
    );
  }
}
