//
//  filter_rule_packs_view.dart
//
//  Settings page for the built-in ad filter: per-category rule packs served
//  from the @mithka_metadata channel, grouped into two editions — 规则包1
//  (targeted, recommended) shown first and 规则包2 (broad). Each pack keeps
//  the channel's own name and carries a switch that is OFF by default.
//  Turning a pack on downloads its rule file (with progress) and enables it;
//  turning it off disables it. Downloads are per-pack: one pack fetching
//  never blocks another switch or the refresh button, and the switch row
//  stays mounted throughout so a cached enable animates smoothly instead of
//  swapping to a progress row. Manual keywords live in KeywordBlockerView
//  and stay separate from these packs.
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
  const FilterRulePacksView({super.key, @visibleForTesting this.storeOverride});

  /// Test-only store injection; production reads the shared singleton.
  final FilterRulePackStore? storeOverride;

  @override
  State<FilterRulePacksView> createState() => _FilterRulePacksViewState();
}

class _FilterRulePacksViewState extends State<FilterRulePacksView> {
  late final FilterRulePackStore _store =
      widget.storeOverride ?? FilterRulePackStore.shared;

  /// Packs with a download in flight, mapped to their latest progress
  /// (null while indeterminate). Per-pack, so toggling one pack never
  /// blocks another.
  final Map<String, double?> _downloading = {};

  /// A fast cached enable must not flash a spinner: progress only becomes
  /// visible once the download is still running after this debounce.
  final Map<String, Timer> _progressTimers = {};
  final Set<String> _progressVisible = {};
  bool _refreshing = false;

  static const _progressDebounce = Duration(milliseconds: 200);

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
    for (final timer in _progressTimers.values) {
      timer.cancel();
    }
    _progressTimers.clear();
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
    // Disabling is always instant: no download, no lock, no progress.
    if (!value) {
      await _store.setPackEnabled(pack.id, false);
      return;
    }
    if (_downloading.containsKey(pack.id)) return;
    setState(() => _downloading[pack.id] = null);
    _progressTimers[pack.id]?.cancel();
    _progressTimers[pack.id] = Timer(_progressDebounce, () {
      if (!mounted || !_downloading.containsKey(pack.id)) return;
      setState(() => _progressVisible.add(pack.id));
    });
    final ok = await _store.setPackEnabled(
      pack.id,
      true,
      onProgress: (progress) {
        if (!mounted || !_downloading.containsKey(pack.id)) return;
        setState(() => _downloading[pack.id] = progress);
      },
    );
    if (!mounted) return;
    _progressTimers.remove(pack.id)?.cancel();
    setState(() {
      _downloading.remove(pack.id);
      _progressVisible.remove(pack.id);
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
        'value2': _riskLabel(pack.riskCode ?? pack.risk),
        'value3': formatMediaByteSize(pack.sizeBytes ?? 0),
      });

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
    final targeted = _store.packs.where((p) => p.isTargeted).toList();
    final broad = _store.packs.where((p) => !p.isTargeted).toList();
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
          else if (_store.packs.isEmpty)
            SettingsNote(
              text: _store.hasCatalogError
                  ? AppStringKeys.filterRulePacksLoadFailed
                  : AppStringKeys.filterRulePacksEmpty,
            )
          else ...[
            if (targeted.isNotEmpty)
              _editionSection(AppStringKeys.filterRulePacksTargeted, targeted),
            if (targeted.isNotEmpty && broad.isNotEmpty)
              const SizedBox(height: AppSpacing.lg),
            if (broad.isNotEmpty)
              _editionSection(AppStringKeys.filterRulePacksBroad, broad),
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

  Widget _editionSection(String titleKey, List<FilterRulePack> packs) {
    return SettingsSection(
      titleKey: titleKey,
      rows: [for (final pack in packs) _packRow(pack)],
    );
  }

  Widget _packRow(FilterRulePack pack) {
    final title = pack.recommended
        ? '${pack.name} · ${AppStrings.t(AppStringKeys.filterRulePackRecommended)}'
        : pack.name;
    // The switch row is ALWAYS mounted — even mid-download — so AppSwitch's
    // 160ms easeOut animation runs on the same element. Swapping the row for
    // a progress row remounted the switch and read as a stiff, flashing jump.
    final row = SettingsSwitchRow(
      key: ValueKey('filter-pack-${pack.id}'),
      title: title,
      subtitle: _meta(pack),
      value: _store.isEnabled(pack.id),
      onChanged: (value) => _toggle(pack, value),
    );
    return Stack(
      children: [
        row,
        if (_progressVisible.contains(pack.id))
          Positioned(
            top: 4,
            right: 12,
            child: SizedBox(
              width: 14,
              height: 14,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                value: _downloading[pack.id],
              ),
            ),
          ),
      ],
    );
  }
}
