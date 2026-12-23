import '../notifications/trade_push.dart';
import '../notifications/firebase_trade_push.dart';
import '../money/money_mode.dart';
import '../money/holding_prices.dart';
import '../money/send_money_flow.dart';
import '../money/real_holdings.dart';
import '../money/live_trade_history.dart';
import '../onboarding/first_stock_followup.dart';
import '../notifications/notification_permission.dart';
import '../daily_desk/daily_desk.dart';
import '../daily_desk/daily_desk_widgets.dart';
import '../workdays/workdays.dart';
import '../workdays/workday_screen.dart';
import '../workdays/career_world.dart';
import '../market/fast_buy_sheet.dart';
import '../market/live_order_flow.dart';
import '../market/live_trading.dart';
import '../community/community.dart';
import '../desk/desk_activity.dart';
import '../../social/relationship.dart';
import '../../ui_review/review_feedback.dart';
import '../settings/product_information_screen.dart';
import '../market/market_catalog.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../../account/account_controller.dart';
import '../../l10n/l10n.dart';
import '../../account/account_data_models.dart' show WalletStockBalance;
import '../../account/config.dart';
import '../../account/guest_session.dart';
import '../../markets/discovery.dart';
import '../../markets/stock_research_host.dart';
import '../../ui_review/review_animated_splash.dart';
import '../account/fund_wallet_sheet.dart';
import '../account/wallet_recovery_link.dart';
import '../account/guest_desk_preserved_screen.dart';
import '../account/guest_desk_recovery_screen.dart';
import '../account/product_sign_in_screen.dart';
import '../design/product_motion_icon.dart';
import '../design/product_notice.dart';
import '../design/product_state_page.dart';
import '../design/product_components.dart';
import '../design/product_theme.dart';
import '../design/product_feedback_scope.dart';
import '../design/keyboard_dismissal.dart';
import '../desk/desk_models.dart';
import '../desk/desk_portfolio_projection.dart';
import '../desk/desk_screen.dart';
import '../desk/persona_picker_page.dart';
import '../desk/wall_street_clock.dart';
import '../floor/floor_screen.dart';
import '../market/market.dart';
import '../market/paper_portfolio_cache.dart';
import '../onboarding/onboarding.dart';
import '../onboarding/product_introduction.dart';
import '../profile/profile_screen.dart';
import '../settings/settings.dart';
import '../shell/product_shell.dart';
import 'http_product_profile_repository.dart';
import 'launch_moments.dart';
import 'product_market_session.dart';
import 'product_session.dart';
import 'package:url_launcher/url_launcher.dart';
import '../analytics/product_events.dart' as events;
import '../analytics/usage_scope.dart';

class TrimmyProductApp extends StatefulWidget {
  const TrimmyProductApp({
    super.key,
    required this.preferences,
    required this.account,
    required this.accountConfigurationFailed,
    this.stockFactsRepository,
    this.showStartupSplash = false,
    this.usage,
  });

  final SharedPreferences preferences;
  final AccountController? account;
  final bool accountConfigurationFailed;
  final bool showStartupSplash;

  /// Usage events (see analytics/usage_scope.dart). The production entry
  /// passes one; none records nothing.
  final events.ProductEvents? usage;

  /// Test/native injection only. Production constructs the credential-free
  /// HTTP reader from the configured public stock API origin.
  final StockFactsRepository? stockFactsRepository;

  @override
  State<TrimmyProductApp> createState() => _TrimmyProductAppState();
}

class _TrimmyProductAppState extends State<TrimmyProductApp> {
  bool _startupFinished = false;
  late final _moneyMode = MoneyModeController(
    widget.preferences,
    widget.account,
  );
  late final ProductSession _session = ProductSession.fromPreferences(
    widget.preferences,
  );

  /// The language chosen in Settings. Follows the phone until someone picks.
  late final _language = AppLocaleController(widget.preferences);

  late bool _real = _moneyMode.real;

  @override
  void initState() {
    super.initState();
    _moneyMode.addListener(_modeChanged);
    Usage(
      widget.usage,
    ).track(events.ProductEvent.appOpen(events.AppOpenSource.launch));
  }

  void _modeChanged() {
    final real = _moneyMode.real;
    if (real == _real) return;
    _real = real;
    Usage(widget.usage).track(events.ProductEvent.modeSwitch(real: real));
  }

  @override
  void dispose() {
    _moneyMode.removeListener(_modeChanged);
    _moneyMode.dispose();
    _session.dispose();
    _language.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AppLocaleScope(
    controller: _language,
    child: MoneyModeScope(
      controller: _moneyMode,
      child: ListenableBuilder(
        listenable: _language,
        builder: (context, _) =>
            UsageScope(recorder: widget.usage, child: _app()),
      ),
    ),
  );

  Widget _app() => MaterialApp(
    title: 'Trimmy',
    debugShowCheckedModeBanner: false,
    theme: productTheme(),
    // Null follows the phone; a choice in Settings rebuilds the app at once.
    locale: _language.locale,
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    localeListResolutionCallback: resolveAppLocale,
    builder: (context, child) =>
        ProductFeedbackScope(child: KeyboardDismissal(child: child!)),
    home: Stack(
      fit: StackFit.expand,
      children: [
        ProductExperience(
          preferences: widget.preferences,
          session: _session,
          account: widget.account,
          accountConfigurationFailed: widget.accountConfigurationFailed,
          stockFactsRepository: widget.stockFactsRepository,
          holdStartupPresentation:
              widget.showStartupSplash && !_startupFinished,
        ),
        if (widget.showStartupSplash && !_startupFinished)
          ReviewColdLaunchPage(
            onContinue: () => setState(() => _startupFinished = true),
          ),
      ],
    ),
  );
}

class ProductExperience extends StatefulWidget {
  const ProductExperience({
    super.key,
    required this.preferences,
    required this.session,
    required this.account,
    required this.accountConfigurationFailed,
    this.stockFactsRepository,
    this.holdStartupPresentation = false,
  });

  final SharedPreferences preferences;
  final ProductSession session;
  final AccountController? account;
  final bool accountConfigurationFailed;
  final StockFactsRepository? stockFactsRepository;
  final bool holdStartupPresentation;

  @override
  State<ProductExperience> createState() => _ProductExperienceState();
}

class _ProductExperienceState extends State<ProductExperience>
    with WidgetsBindingObserver {
  CommunityRepository? _community;
  WorkdayController? _dailyDesk;

  /// The short desk story offered on days with no workday (weekends and
  /// market holidays). Created only on those days.
  DailyDeskController? _deskStory;
  bool _deskStoryOpening = false;
  int _communityEpoch = 0;
  static const guestChoiceKey = 'trimmy.entry.guest-chosen.v1';
  late bool _guestAccessApproved =
      widget.preferences.getBool(guestChoiceKey) == true;
  bool _acceptingGuest = false;
  bool _entryAccountGateOpen = false;
  bool _skipIntroAfterAuth = false;
  bool _accountEntryRunning = false;
  bool _accountEntryFailed = false;
  Future<void>? _paperOpeningRequest;
  bool _catalogRequested = false;
  final _shellKey = GlobalKey<ProductShellState>();
  final _http = http.Client();
  final _career = CareerController();
  final _missions = CareerMissionsController();
  late final _careerDayContext = CareerDayContextController(
    mutationStore: PreferencesCareerDayContextMutationStore(widget.preferences),
  );
  Timer? _careerDateTimer;
  ProductMarketSession? _market;
  LiveTradingCapabilities? _liveCapabilities;
  Future<void>? _liveCapabilitiesRequest;
  bool _liveCapabilitiesFailed = false;

  Future<void> _refreshLiveCapabilities() {
    return _liveCapabilitiesRequest ??= _readLiveCapabilities().whenComplete(
      () {
        _liveCapabilitiesRequest = null;
      },
    );
  }

  Future<void> _readLiveCapabilities() async {
    final origin = PracticeAccountConfig.fromEnvironment().apiUri;
    if (origin == null) return;
    try {
      final capabilities = await fetchLiveTradingCapabilities(
        origin,
        client: _http,
      );
      if (!mounted) return;
      setState(() {
        _liveCapabilities = capabilities;
        _liveCapabilitiesFailed = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _liveCapabilities = null;
        _liveCapabilitiesFailed = true;
      });
    }
    if (mounted) _portfolioViewRevision.value++;
  }

  /// Every token Real mode can buy, straight from the capabilities. Company
  /// names and logos are added only when the catalog already has them, so
  /// hundreds of tokens never mean hundreds of lookups.
  Future<List<FastBuyAsset>> _tradeableFastBuyAssets() async {
    await _refreshLiveCapabilities();
    final caps = _liveCapabilities;
    if (caps == null) throw const FormatException('Trading unavailable');
    if (!caps.enabled) return const [];
    final known = <String, MarketCompany?>{};
    final rows = <FastBuyAsset>[];
    for (final asset in caps.tradeableAssets) {
      final company = known.putIfAbsent(
        asset.assetId,
        () => _knownCompany(asset.assetId),
      );
      rows.add(
        FastBuyAsset(
          assetId: asset.assetId,
          mint: asset.mint,
          name: asset.name,
          symbol: asset.symbol,
          issuer: caps.issuerFor(asset).name,
          companyName: company?.name,
          logoUrl: company?.logoUrl,
          brandColor: company?.brandColor ?? const Color(0xFFE7E0FA),
        ),
      );
    }
    return rows;
  }

  /// The company behind a chosen Fast buy token, with that token selected.
  /// Discovery must list the same token for the same company.
  Future<MarketCompany?> _openTradeableAsset(FastBuyAsset asset) async {
    final company =
        _knownCompany(asset.assetId) ??
        await _market?.findCompany(asset.assetId);
    final caps = _liveCapabilities;
    if (company == null ||
        caps == null ||
        !caps.variantsFor(company).any((v) => v.mint == asset.mint)) {
      return null;
    }
    return company.withVariant(asset.mint);
  }

  TradePushController? _tradePush;

  void _realPortfolioChanged() {
    _tradePush?.bind();
    if (!mounted) return;
    _portfolioViewRevision.value++;
    unawaited(_resolveHoldingCompanies());
    unawaited(_refreshHoldingPrices());
  }

  Future<void> _refreshRealPortfolio() async {
    await widget.account?.refreshPortfolio();
    if (mounted) _portfolioViewRevision.value++;
  }

  http.Client? _stockFactsTransport;
  HoldingPrices? _holdingPrices;
  Map<String, double> _holdingUsd = const {};
  String _holdingPricesKey = '';
  DateTime? _holdingPricesReadAt;
  bool _readingHoldingPrices = false;
  HttpStockFactsRepository? _httpStockFacts;
  MarketFactsController? _marketFacts;
  AccountController? _orderAccount;
  AccountPhase? _paperAccountPhase;
  String? _paperPrincipalHint;
  String? _paperPrincipalKey;
  String? _routeIdentity;
  HttpPaperOrderRepository? _httpOrders;
  HttpPaperPortfolioRepository? _httpPortfolio;
  HttpPaperResetRepository? _httpPaperReset;
  PaperResetController? _paperReset;
  HttpProductProfileRepository? _httpProductProfile;
  HttpReasonSharingRepository? _httpReasonSharing;
  OwnReasonHistory? _ownReasons;
  late final _reasonPrivacy = ReasonPrivacyController(
    mutationStore: PreferencesReasonPrivacyMutationStore(widget.preferences),
  );
  Route<PaperOrderReceipt>? _companyRoute;
  Route<PaperReasonReceipt>? _reasonRoute;
  final PaperPortfolioSession _portfolioSession = PaperPortfolioSession();
  final ValueNotifier<int> _portfolioViewRevision = ValueNotifier(0);
  PaperPortfolioBinding? _portfolioBinding;
  Timer? _portfolioValuationTimer;
  PaperPortfolioSnapshot? get _portfolio => _portfolioSession.snapshot;
  PaperOrderReceipt? get _latestReceipt => _portfolioSession.pendingReceipt;
  MarketCompany? _latestCompany;
  final Map<String, MarketCompany> _holdingCompanies = {};
  final Set<String> _resolvingHoldings = {};
  final Set<String> _reasonedOrderIds = <String>{};
  bool _portfolioLoading = false;
  bool _paperOpening = false;
  bool _settingsOpen = false;
  bool _assetOpening = false;
  bool _portfolioRefreshQueued = false;
  bool _paperResetApplying = false;
  int _portfolioGeneration = 0;
  PaperOrderFailure? _portfolioFailure;
  GuestSessionFailure? _guestDeskRecovery;
  bool _preservedGuestNoticeAcknowledged = false;
  String? _promotionMutationId;
  String? _promotionPrincipalKey;
  String? _promotionStorageKey;
  CareerRank? _promotionTarget;
  bool _promotionPreparing = false;
  bool _reminderCareerPending = false;

  void _onReminderCareer() {
    if (!mounted) return;
    setState(() => _reminderCareerPending = true);
  }

  Future<void> _consumeReminderCareer() async {
    if (await ProductNotificationPermission.consumeOpenCareer() && mounted) {
      UsageScope.of(
        context,
      ).track(events.ProductEvent.appOpen(events.AppOpenSource.reminder));
      _onReminderCareer();
    }
  }

  void _syncReminder() {
    final principal = _paperPrincipalKey, account = widget.account;
    if (principal != null && account?.reminderPreferenceSync != null) {
      unawaited(
        account!.syncReminderPreferences().catchError((Object _) {}).then((_) {
          if (mounted &&
              _paperPrincipalKey == principal &&
              identical(widget.account, account)) {
            _applyReminder();
          }
        }),
      );
    }
    _applyReminder();
  }

  void _applyReminder() {
    // Restoration and temporary connection loss are not a sign-out.
    if (_paperPrincipalKey == null) return;
    final preference = ReminderPreferences.read(
      widget.preferences,
      _paperPrincipalKey!,
    );
    // Do not replace a known future assignment with a guessed reminder while loading.
    if (_dailyDesk?.journey == null &&
        preference != null &&
        preference != ReminderPreference.off) {
      return;
    }
    unawaited(
      ReminderPreferences.sync(
        widget.preferences,
        _paperPrincipalKey,
        journey: _dailyDesk?.journey,
      ),
    );
  }

  bool get _realMoney => MoneyModeScope.isReal(context);

  bool get _signedIn => widget.account?.phase == AccountPhase.active;

  bool get _needsAccountChoice {
    if (_signedIn || _guestAccessApproved) return false;
    if (_entryAccountGateOpen) return true;
    return switch (widget.session.launchStep) {
      ProductLaunchStep.onboarding || ProductLaunchStep.firstTrade => false,
      ProductLaunchStep.firstPosition =>
        (widget.preferences.getInt(
                  FirstStockFollowup.stepKey(_paperPrincipalKey ?? 'local'),
                ) ??
                0) >=
            1,
      ProductLaunchStep.dayOne ||
      ProductLaunchStep.saveDesk ||
      ProductLaunchStep.app => true,
    };
  }

  GuestSessionFailure? get _guestRecoveryFailure {
    if (widget.account?.phase != AccountPhase.guest) return null;
    for (final failure in [
      _guestDeskRecovery,
      widget.session.remoteGuestFailure,
      _career.guestSessionFailure,
      _missions.guestSessionFailure,
      _careerDayContext.guestSessionFailure,
      _reasonPrivacy.guestSessionFailure,
    ]) {
      if (_isTerminalGuestFailure(failure)) return failure;
    }
    return null;
  }

  bool _isTerminalGuestFailure(GuestSessionFailure? failure) =>
      failure == GuestSessionFailure.expired ||
      failure == GuestSessionFailure.revoked;

  void _recordGuestSessionFailure(GuestSessionFailure failure, int generation) {
    if (!mounted ||
        generation != _portfolioGeneration ||
        widget.account?.phase != AccountPhase.guest ||
        !_isTerminalGuestFailure(failure)) {
      return;
    }
    if (_guestDeskRecovery != failure) {
      setState(() => _guestDeskRecovery = failure);
    }
    Navigator.maybeOf(context)?.popUntil((route) => route.isFirst);
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _career.addListener(_careerChanged);
    _missions.addListener(_careerChanged);
    _careerDayContext.addListener(_careerDayContextChanged);
    _reasonPrivacy.addListener(_reasonPrivacyChanged);
    widget.account?.addListener(_realPortfolioChanged);
    final pushOrigin = PracticeAccountConfig.fromEnvironment().apiUri;
    if (pushOrigin != null) {
      _tradePush = TradePushController(
        preferences: widget.preferences,
        origin: pushOrigin,
        language: () => _workdayLanguage ?? 'en',
        identityReady: () => !const {
          AccountPhase.initializing,
          AccountPhase.connecting,
        }.contains(widget.account?.phase),
        identity: () {
          final account = widget.account;
          final id = account?.accountId;
          if (account == null ||
              account.phase != AccountPhase.active ||
              id == null) {
            return null;
          }
          return PushIdentity(
            id,
            () async => (await account.freshIdentityToken()).token,
          );
        },
        device: FirebaseTradePushDevice(),
        onOpen: () {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && _signedIn) _openHistory(forceReal: true);
          });
        },
        onForeground: () {
          if (mounted) unawaited(_refreshRealPortfolio());
        },
      )..bind();
    }

    unawaited(_refreshLiveCapabilities());
    ProductNotificationPermission.setOnOpenCareer(() {
      unawaited(_consumeReminderCareer());
    });
    unawaited(_consumeReminderCareer());
  }

  void _reasonPrivacyChanged() {
    if (mounted) setState(() {});
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final usage = UsageScope.of(context).recorder;
    if (state == AppLifecycleState.paused) unawaited(usage?.flush());
    if (state != AppLifecycleState.resumed) return;
    unawaited(usage?.resumed());
    _syncReminder();
    unawaited(_tradePush?.refresh());
    unawaited(_consumeReminderCareer());
    if (_dailyDesk != null) unawaited(_dailyDesk!.refresh());
    _expirePortfolioValuation();
    unawaited(_refreshPortfolio());
    unawaited(_refreshLiveCapabilities());
    unawaited(_refreshCareerDayContext(refreshDependents: true));
  }

  void _careerChanged() {
    _scheduleCareerDateRefresh();
    if (mounted) setState(() {});
  }

  void _careerDayContextChanged() => _scheduleCareerDateRefresh();

  void _scheduleCareerDateRefresh() {
    _careerDateTimer?.cancel();
    if (_careerDayContext.principalKey == null) return;
    final now = DateTime.now().toUtc();
    final nextDayAt = _careerDayContext.failure == null
        ? _careerDayContext.context?.nextDayAt
        : null;
    final delay = careerDayRefreshDelay(now: now, nextDayAt: nextDayAt);
    _careerDateTimer = Timer(delay, () {
      if (mounted) {
        if (_dailyDesk != null) unawaited(_dailyDesk!.refresh());
        unawaited(_refreshCareerDayContext(refreshDependents: true));
      }
    });
  }

  Future<void> _refreshCareerDayContext({
    required bool refreshDependents,
  }) async {
    final generation = _portfolioGeneration;
    final principalKey = _paperPrincipalKey;
    if (principalKey == null) return;
    final previousDate = _careerDayContext.context?.serverDate;
    final configured = await _careerDayContext.synchronize();
    if (!mounted ||
        generation != _portfolioGeneration ||
        principalKey != _paperPrincipalKey) {
      return;
    }
    final dateChanged =
        previousDate != null &&
        _careerDayContext.context?.serverDate != previousDate;
    if (refreshDependents || configured || dateChanged) {
      await Future.wait([_career.refresh(), _missions.refresh()]);
      if (!mounted ||
          generation != _portfolioGeneration ||
          principalKey != _paperPrincipalKey) {
        return;
      }
    }
    _scheduleCareerDateRefresh();
  }

  Future<void> _bindCareerDayContext({
    required String principalKey,
    required CareerRepository repository,
    required int generation,
  }) async {
    final configured = await _careerDayContext.bind(
      principalKey: principalKey,
      repository: repository,
    );
    if (!mounted ||
        generation != _portfolioGeneration ||
        principalKey != _paperPrincipalKey) {
      return;
    }
    if (configured) {
      await Future.wait([_career.refresh(), _missions.refresh()]);
      if (!mounted ||
          generation != _portfolioGeneration ||
          principalKey != _paperPrincipalKey) {
        return;
      }
    }
    _scheduleCareerDateRefresh();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    UsageLocale.tag = Localizations.localeOf(context).toLanguageTag();
    _usageSharing.value ??= UsageScope.of(context).recorder?.enabled;
    // Reminders are planned ahead in the app's language. A language change
    // rewrites the one already scheduled.
    if (ProductNotificationPermission.useLanguage(context.l10n)) {
      _applyReminder();
    }
    // Workday text comes in the app's language: a change reads it again.
    final workdayLanguage = _workdayLanguageFor(
      Localizations.maybeLocaleOf(context),
    );
    final desk = _dailyDesk, story = _deskStory;
    if (_workdayLanguageSeen &&
        workdayLanguage != _workdayLanguage &&
        desk != null) {
      scheduleMicrotask(desk.refresh);
    }
    if (_workdayLanguageSeen &&
        workdayLanguage != _workdayLanguage &&
        story != null) {
      scheduleMicrotask(story.refresh);
    }
    // Trade alerts are written by the server in the language last registered.
    if (_workdayLanguageSeen && workdayLanguage != _workdayLanguage) {
      scheduleMicrotask(() => unawaited(_tradePush?.refresh()));
    }
    _workdayLanguage = workdayLanguage;
    _workdayLanguageSeen = true;
    if (_market == null) {
      final controller = StockResearchScope.of(
        context,
        listen: false,
      ).controller;
      final origin = controller.apiOrigin;
      if (origin != null) {
        try {
          final injected = widget.stockFactsRepository;
          StockFactsRepository repository;
          if (injected != null) {
            repository = injected;
          } else {
            final transport = http.Client();
            final httpRepository = HttpStockFactsRepository(
              transport: transport,
              baseUri: origin,
            );
            _stockFactsTransport = transport;
            _httpStockFacts = httpRepository;
            repository = httpRepository;
          }
          _marketFacts = MarketFactsController(repository: repository);
        } catch (_) {
          _httpStockFacts?.close();
          _stockFactsTransport?.close();
          _httpStockFacts = null;
          _stockFactsTransport = null;
          _marketFacts = null;
        }
      }
      if (origin != null) _holdingPrices = HoldingPrices(origin);
      final market = ProductMarketSession(
        controller,
        facts: _marketFacts,
        catalog: origin == null ? null : HttpMarketCatalogGateway(origin),
      )..addListener(_marketChanged);
      _market = market;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && identical(_market, market)) {
          unawaited(market.loadStarterPicks());
        }
      });
    }
    _syncPaperRepositories();
  }

  @override
  void didUpdateWidget(covariant ProductExperience oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.account != widget.account) {
      oldWidget.account?.removeListener(_realPortfolioChanged);
      widget.account?.addListener(_realPortfolioChanged);
      _tradePush?.bind();
    }
    _syncPaperRepositories();
  }

  void _marketChanged() {
    if (mounted) setState(() {});
  }

  void _syncPaperRepositories() {
    final account = widget.account;
    final phase = account?.phase;
    if (phase == AccountPhase.active) _entryAccountGateOpen = false;
    if (phase == AccountPhase.active && _guestAccessApproved) {
      _guestAccessApproved = false;
      unawaited(widget.preferences.remove(guestChoiceKey));
    }
    final ready = phase == AccountPhase.guest || phase == AccountPhase.active;
    final principalHint = phase == AccountPhase.active
        ? account?.accountId
        : phase == AccountPhase.guest
        ? 'guest'
        : null;
    final accountControllerChanged =
        _orderAccount != null && !identical(account, _orderAccount);
    if (identical(account, _orderAccount) &&
        phase == AccountPhase.guest &&
        _guestDeskRecovery != null) {
      return;
    }
    if (identical(account, _orderAccount) &&
        ready == (_httpOrders != null || _paperOpening) &&
        _paperPrincipalHint == principalHint) {
      return;
    }
    _dismissTradingRoutes();
    if (accountControllerChanged) _dismissIdentityBoundRoutes();
    if (phase == AccountPhase.error &&
        _routeIdentity?.startsWith('active:') == true) {
      _dismissIdentityBoundRoutes();
    }
    _career.unbind();
    _missions.unbind();
    _careerDayContext.unbind();
    _reasonPrivacy.unbind();
    _httpOrders?.close();
    _httpPortfolio?.close();
    _httpPaperReset?.close();
    _paperReset?.dispose();
    _httpProductProfile?.close();
    _dailyDesk?.dispose();
    _dailyDesk = null;
    _deskStory?.dispose();
    _deskStory = null;
    _community?.close();
    _community = null;
    _httpReasonSharing?.close();
    _ownReasons?.clear(notify: false);
    _httpOrders = null;
    _httpPortfolio = null;
    _httpPaperReset = null;
    _paperReset = null;
    _httpProductProfile = null;
    _httpReasonSharing = null;
    _ownReasons = null;
    _portfolioValuationTimer?.cancel();
    _portfolioBinding = null;
    if (account == null || accountControllerChanged) {
      _portfolioSession.unbind();
    } else {
      _portfolioSession.suspend();
    }
    _latestCompany = null;
    _reasonedOrderIds.clear();
    _portfolioFailure = null;
    _guestDeskRecovery = null;
    if (account == null ||
        accountControllerChanged ||
        (phase == AccountPhase.guest &&
            _paperAccountPhase == AccountPhase.active) ||
        (phase == AccountPhase.active &&
            _paperPrincipalHint != null &&
            _paperPrincipalHint != principalHint)) {
      unawaited(ProductNotificationPermission.setReminder('off'));
    }
    _paperPrincipalKey = null;
    _accountEntryFailed = false;
    _accountEntryRunning = false;
    _forgetPendingPromotion();
    _paperOpening = false;
    _portfolioRefreshQueued = false;
    _paperResetApplying = false;
    _portfolioLoading = ready;
    _portfolioGeneration++;
    _orderAccount = account;
    _paperAccountPhase = phase;
    _paperPrincipalHint = principalHint;
    _preservedGuestNoticeAcknowledged = false;
    widget.session.unbindRemote(useLocalFallback: account == null);
    if (account == null) {
      if (_routeIdentity != null) {
        _routeIdentity = null;
        _dismissIdentityBoundRoutes();
      }
      return;
    }
    if (!ready) return;
    _paperOpening = true;
    final opening = _openPaperRepositories(
      account: account,
      phase: phase!,
      principalHint: principalHint!,
      generation: _portfolioGeneration,
    );
    _paperOpeningRequest = opening;
    unawaited(
      opening.whenComplete(() {
        if (identical(_paperOpeningRequest, opening)) {
          _paperOpeningRequest = null;
        }
      }),
    );
  }

  Future<void> _openPaperRepositories({
    required AccountController account,
    required AccountPhase phase,
    required String principalHint,
    required int generation,
  }) async {
    HttpPaperOrderRepository? orders;
    HttpPaperPortfolioRepository? portfolio;
    HttpPaperResetRepository? paperResetRepository;
    PaperResetController? paperReset;
    HttpProductProfileRepository? productProfile;
    HttpReasonSharingRepository? reasonSharing;
    try {
      final principalKey = await account.paperPrincipalKey();
      if (!mounted ||
          generation != _portfolioGeneration ||
          !identical(account, widget.account) ||
          account.phase != phase ||
          _paperPrincipalHint != principalHint) {
        return;
      }
      if (phase == AccountPhase.active && principalKey != account.accountId) {
        throw const PaperOrderException(PaperOrderFailure.accountRequired);
      }
      _acceptRouteIdentity(phase, principalKey);
      final config = PracticeAccountConfig.fromEnvironment();
      final api = config.apiUri;
      if (!config.enabled || api == null) {
        throw const PaperOrderException(PaperOrderFailure.unavailable);
      }
      orders = HttpPaperOrderRepository(
        client: _http,
        baseUri: api,
        authorization: account.paperAuthorization,
        onGuestSessionFailure: (failure) =>
            _recordGuestSessionFailure(failure, generation),
      );
      portfolio = HttpPaperPortfolioRepository(
        transport: _http,
        baseUri: api,
        authorizationProvider: account.paperAuthorization,
        onGuestSessionFailure: (failure) =>
            _recordGuestSessionFailure(failure, generation),
      );
      paperResetRepository = HttpPaperResetRepository(
        transport: _http,
        baseUri: api,
        authorizationProvider: account.paperAuthorization,
        onGuestSessionFailure: (failure) =>
            _recordGuestSessionFailure(failure, generation),
      );
      paperReset = PaperResetController(
        principalKey: principalKey,
        repository: paperResetRepository,
        store: PreferencesPaperResetMutationStore(widget.preferences),
        mutationId: paperUuidV4,
      );
      try {
        await paperReset.initialize();
      } on PaperResetException {
        // A corrupt pending record blocks reset without blocking the desk.
      }
      productProfile = HttpProductProfileRepository(
        transport: _http,
        baseUri: api,
        authorizationProvider: account.paperAuthorization,
        onGuestSessionFailure: (failure) =>
            _recordGuestSessionFailure(failure, generation),
      );
      reasonSharing = HttpReasonSharingRepository(
        client: _http,
        baseUri: api,
        authorizationProvider: account.paperAuthorization,
        onGuestSessionFailure: (failure) =>
            _recordGuestSessionFailure(failure, generation),
      );
      final cachedPortfolio = PaperPortfolioCache.read(
        widget.preferences,
        principalKey,
      );
      await widget.session.bindRemote(
        principalKey: principalKey,
        repository: productProfile,
        mutationIdFactory: paperUuidV4,
      );
      final restoredPortfolio = await cachedPortfolio;
      if (!mounted ||
          generation != _portfolioGeneration ||
          !identical(account, widget.account) ||
          account.phase != phase) {
        orders.close();
        portfolio.close();
        paperResetRepository.close();
        paperReset.dispose();
        productProfile.close();
        reasonSharing.close();
        return;
      }
      setState(() {
        final binding = _portfolioSession.bind(principalKey);
        _portfolioBinding = binding;
        _paperPrincipalKey = principalKey;
        _syncReminder();
        // Ties this install to the desk it now uses, so retention counts
        // people rather than launches.
        unawaited(
          UsageScope.of(context).recorder?.link(
            principalKey,
            using: () async => (await account.paperAuthorization()).headerValue,
          ),
        );
        _httpOrders = orders;
        _httpPortfolio = portfolio;
        _httpPaperReset = paperResetRepository;
        _paperReset = paperReset;
        _httpProductProfile = productProfile;
        _httpReasonSharing = reasonSharing;
        _ownReasons = OwnReasonHistory(reasonSharing!);
        if (phase == AccountPhase.active) {
          _community = CommunityRepository(api, account.paperAuthorization);
        }
        final restore = PaperPortfolioCache.selectForRestore(
          cached: restoredPortfolio,
          current: _portfolioSession.snapshot,
          pendingResetBaseRevision: paperReset!.state.pending?.baseRevision,
        );
        if (restore != null) {
          _portfolioSession.acceptSnapshot(binding, restore);
        }
        _paperOpening = false;
        _portfolioLoading = false;
      });
      _schedulePortfolioValuationExpiry();
      unawaited(
        _career.bind(principalKey: principalKey, repository: orders.career),
      );
      unawaited(
        _missions.bind(principalKey: principalKey, repository: orders.career),
      );
      unawaited(
        _bindCareerDayContext(
          principalKey: principalKey,
          repository: orders.career,
          generation: generation,
        ),
      );
      unawaited(
        _reasonPrivacy.bind(
          principalKey: principalKey,
          repository: reasonSharing,
        ),
      );
      unawaited(_refreshPortfolio());
      if (paperReset.state.hasPendingMutation) {
        unawaited(_resumePendingPaperReset());
      }
    } catch (error) {
      orders?.close();
      portfolio?.close();
      paperResetRepository?.close();
      paperReset?.dispose();
      productProfile?.close();
      reasonSharing?.close();
      if (mounted && generation == _portfolioGeneration) {
        setState(() {
          _paperOpening = false;
          _portfolioLoading = false;
          if (error is GuestSessionException &&
              _isTerminalGuestFailure(error.failure)) {
            _guestDeskRecovery = error.failure;
            _portfolioFailure = null;
          } else {
            _portfolioFailure = error is PaperOrderException
                ? error.failure
                : PaperOrderFailure.unavailable;
          }
        });
      }
    }
  }

  Future<void> _retryPaperDesk() async {
    if (_httpPortfolio != null) {
      await _refreshPortfolio();
      return;
    }
    _syncPaperRepositories();
  }

  Future<void> _resumePendingPaperReset() async {
    try {
      await _performPaperReset(resumePending: true);
    } catch (_) {
      // The exact mutation remains durable after ambiguous failures. Terminal
      // guest failures also flow through the existing recovery screen.
    }
  }

  Future<SettingsPaperResetReceipt> _resetPaperFromSettings() async {
    try {
      final result = await _performPaperReset(resumePending: false);
      final current = _portfolio;
      final currentIsNewer =
          current != null && current.revision > result.receipt.revision;
      return SettingsPaperResetReceipt(
        revision: result.receipt.revision,
        currentRevision: currentIsNewer
            ? current.revision
            : result.receipt.revision,
        paperBalance: _groupPaperBalance(
          currentIsNewer ? current.cashPaper : result.portfolio.cashPaper,
        ),
        resetAt: result.receipt.resetAt,
      );
    } on PaperResetException catch (error) {
      if (error.failure == PaperResetFailure.staleRevision) {
        await _refreshPortfolio();
      }
      throw SettingsPaperResetException(_settingsResetFailure(error.failure));
    } on GuestSessionException {
      throw const SettingsPaperResetException(
        SettingsPaperResetFailure.accountRequired,
      );
    }
  }

  Future<PaperResetResult> _performPaperReset({
    required bool resumePending,
  }) async {
    final controller = _paperReset;
    final repository = _httpPaperReset;
    final orders = _httpOrders;
    final binding = _portfolioBinding;
    final principalKey = _paperPrincipalKey;
    final current = _portfolio;
    final generation = _portfolioGeneration;
    if (controller == null ||
        repository == null ||
        orders == null ||
        binding == null ||
        principalKey == null ||
        current == null ||
        _paperResetApplying ||
        !_portfolioSession.isCurrent(binding)) {
      throw const PaperResetException(PaperResetFailure.unavailable);
    }
    if (controller.state.failure == PaperResetFailure.protectedStorage &&
        !controller.state.hasPendingMutation) {
      throw const PaperResetException(PaperResetFailure.protectedStorage);
    }

    _dismissTradingRoutes();
    setState(() => _paperResetApplying = true);
    try {
      final result = resumePending
          ? await controller.resumePending()
          : await controller.submit(baseRevision: current.revision);
      if (!mounted ||
          generation != _portfolioGeneration ||
          principalKey != _paperPrincipalKey ||
          !identical(controller, _paperReset) ||
          !identical(repository, _httpPaperReset) ||
          !identical(orders, _httpOrders) ||
          !_portfolioSession.isCurrent(binding)) {
        return result;
      }

      final snapshot = result.portfolio.toSnapshot();
      var applied = false;
      setState(() {
        applied = _portfolioSession.acceptResetSnapshot(
          binding,
          snapshot,
          previousRevision: result.receipt.previousRevision,
        );
        if (applied) {
          _latestCompany = null;
          _reasonedOrderIds.clear();
          _portfolioFailure = null;
        }
      });
      if (applied) {
        _portfolioValuationTimer?.cancel();
        orders.invalidateOpenQuotes();
        // A reset starts a new desk cycle, which changes which of the
        // viewer's reasons count as current.
        _ownReasons?.clear();
      }
      var resetFloorPersisted = false;
      try {
        await PaperPortfolioCache.invalidate(
          widget.preferences,
          principalKey,
          minimumRevision: result.receipt.revision,
        );
        final confirmed = _portfolioSession.snapshot;
        if (confirmed != null &&
            confirmed.revision >= result.receipt.revision) {
          await PaperPortfolioCache.write(
            widget.preferences,
            principalKey,
            confirmed,
          );
        }
        resetFloorPersisted = true;
      } catch (_) {
        // Keep the exact reset pending when the durable floor or confirmed
        // current snapshot could not be handled safely.
      }
      if (resetFloorPersisted) {
        try {
          await controller.acknowledgeApplied(result);
        } catch (_) {
          // The reset and its durable revision floor are confirmed. Keeping
          // the exact mutation is safe and lets a later replay clean it up.
        }
      }
      await _refreshPortfolio();
      return result;
    } finally {
      if (mounted &&
          generation == _portfolioGeneration &&
          identical(controller, _paperReset)) {
        setState(() => _paperResetApplying = false);
      }
    }
  }

  SettingsPaperResetFailure _settingsResetFailure(
    PaperResetFailure failure,
  ) => switch (failure) {
    PaperResetFailure.staleRevision => SettingsPaperResetFailure.staleRevision,
    PaperResetFailure.notNeeded => SettingsPaperResetFailure.notNeeded,
    PaperResetFailure.offline => SettingsPaperResetFailure.offline,
    PaperResetFailure.timeout => SettingsPaperResetFailure.timeout,
    PaperResetFailure.accountRequired =>
      SettingsPaperResetFailure.accountRequired,
    PaperResetFailure.rateLimited => SettingsPaperResetFailure.rateLimited,
    PaperResetFailure.unavailable => SettingsPaperResetFailure.unavailable,
    PaperResetFailure.conflict ||
    PaperResetFailure.revisionExhausted ||
    PaperResetFailure.rejected ||
    PaperResetFailure.protectedStorage => SettingsPaperResetFailure.rejected,
  };

  String _groupPaperBalance(String value) {
    final parts = value.split('.');
    final whole = parts.first;
    final grouped = whole.replaceAllMapped(
      RegExp(r'\B(?=(\d{3})+(?!\d))'),
      (_) => ',',
    );
    return parts.length == 1 ? grouped : '$grouped.${parts.last}';
  }

  Future<void> _prepareIntroduction() async {
    final account = widget.account;
    if (account == null) return;
    await account.initialize().timeout(const Duration(seconds: 10));
    if (!mounted || !identical(account, widget.account)) {
      throw const FormatException('Account changed. Please try again.');
    }
    if (account.phase == AccountPhase.error) {
      await account.retryConnection().timeout(const Duration(seconds: 10));
    }
    if (!mounted || !identical(account, widget.account)) {
      throw const FormatException('Account changed. Please try again.');
    }
    _syncPaperRepositories();
    final generation = _portfolioGeneration;
    await _paperOpeningRequest;
    if (!mounted || !identical(account, widget.account)) {
      throw const FormatException('Account changed. Please try again.');
    }
    if (widget.session.remotePrincipalKey != null &&
        !widget.session.remoteProfileUsable) {
      await widget.session.retryRemoteRead();
    }
    if (!mounted ||
        !identical(account, widget.account) ||
        generation != _portfolioGeneration ||
        _paperPrincipalKey == null ||
        !widget.session.remoteBoundTo(_paperPrincipalKey!) ||
        !widget.session.remoteProfileUsable) {
      throw const FormatException('Couldn’t connect. Please try again.');
    }
  }

  Widget _introduction() => ProductIntroduction(
    key: const ValueKey('product-introduction'),
    showWelcomeNote: true,
    onContinue: () async {
      await _prepareIntroduction();
      if (mounted) await widget.session.beginIntroduction();
    },
    onSkip: () async {
      await _prepareIntroduction();
      if (mounted) await widget.session.skipIntroduction();
    },
    onHaveAccount: _openSignIn,
  );

  Future<void> _retryProductProfile() async {
    if (widget.session.remotePrincipalKey != null) {
      await widget.session.retryRemoteRead();
      return;
    }
    final account = widget.account;
    if (account?.phase == AccountPhase.error) {
      await account!.retryConnection();
      if (!mounted || !identical(account, widget.account)) return;
    }
    _syncPaperRepositories();
  }

  Future<void> _startNewGuestDesk() async {
    final account = widget.account;
    if (account == null || !account.canStartNewGuestDesk) {
      throw const GuestSessionException(GuestSessionFailure.unavailable);
    }
    await account.startNewGuestDesk(observedFailure: _guestRecoveryFailure);
    if (!mounted || !identical(account, widget.account)) return;
    _guestDeskRecovery = null;
    _invalidatePaperIdentity();
  }

  PaperOrderRepository get _orders =>
      _paperDeskReady ? _httpOrders! : const _UnavailablePaperOrderRepository();

  bool get _paperDeskReady =>
      _httpOrders != null &&
      _portfolio != null &&
      !_portfolioLoading &&
      !_paperResetApplying &&
      _portfolioFailure == null;

  String _paperDeskMessage(AppLocalizations l10n) {
    if (_portfolioLoading || _paperAccountPhase == AccountPhase.initializing) {
      return l10n.appPaperDeskOpening;
    }
    return switch (_portfolioFailure) {
      PaperOrderFailure.offline => l10n.appPaperDeskOffline,
      PaperOrderFailure.timeout => l10n.appPaperDeskTimeout,
      PaperOrderFailure.accountRequired => l10n.appPaperDeskSession,
      _ => l10n.appPaperDeskUnavailable,
    };
  }

  String? _careerStatusMessage(AppLocalizations l10n) {
    if (_career.stale) return l10n.appCareerStale;
    return _career.failure == null ? null : _career.message(l10n);
  }

  String? _missionsStatusMessage(AppLocalizations l10n) {
    if (_careerMissionMismatch) return l10n.appMissionsMismatch;
    if (_missions.stale) return l10n.appMissionsStale;
    return switch (_missions.failure) {
      CareerFailure.offline => l10n.appMissionsOffline,
      CareerFailure.timeout => l10n.appMissionsTimeout,
      CareerFailure.accountRequired => l10n.appMissionsSession,
      CareerFailure.rateLimited => l10n.appMissionsRateLimited,
      CareerFailure.profileRequired => l10n.appMissionsProfileRequired,
      null => null,
      _ => l10n.appMissionsUnavailable,
    };
  }

  bool get _careerMissionMismatch {
    final summary = _career.summary;
    final board = _missions.board;
    return summary != null &&
        board != null &&
        (summary.revision != board.revision ||
            summary.rank.id != board.currentRank);
  }

  CareerMissionBoard? get _coherentMissionBoard {
    final summary = _career.summary;
    final board = _missions.board;
    if (summary == null ||
        board == null ||
        summary.revision != board.revision ||
        summary.rank.id != board.currentRank) {
      return null;
    }
    return board;
  }

  Future<void> _refreshPortfolio() async {
    final repository = _httpPortfolio;
    final account = _orderAccount;
    final principalKey = _paperPrincipalKey;
    final binding = _portfolioBinding;
    if (repository == null ||
        account == null ||
        principalKey == null ||
        binding == null ||
        !mounted) {
      return;
    }
    if (_portfolioLoading) {
      _portfolioRefreshQueued = true;
      return;
    }
    _portfolioLoading = true;
    final generation = _portfolioGeneration;
    try {
      if (await account.paperPrincipalKey() != principalKey) {
        _invalidatePaperIdentity();
        return;
      }
      final snapshot = await repository.read();
      if (!mounted ||
          generation != _portfolioGeneration ||
          !identical(repository, _httpPortfolio)) {
        return;
      }
      final currentPrincipalKey = await account.paperPrincipalKey();
      if (!mounted ||
          generation != _portfolioGeneration ||
          !identical(repository, _httpPortfolio)) {
        return;
      }
      if (currentPrincipalKey != principalKey) {
        _invalidatePaperIdentity();
        return;
      }
      var accepted = false;
      setState(() {
        accepted = _portfolioSession.acceptSnapshot(binding, snapshot);
        if (accepted) _portfolioFailure = null;
      });
      if (!accepted) return;
      _schedulePortfolioValuationExpiry();
      unawaited(_resolveHoldingCompanies());
      unawaited(
        PaperPortfolioCache.write(widget.preferences, principalKey, snapshot),
      );
      final resetState = _paperReset?.state;
      if (!_paperResetApplying &&
          resetState?.hasPendingMutation == true &&
          resetState?.failure != PaperResetFailure.rateLimited &&
          resetState?.failure != PaperResetFailure.protectedStorage) {
        unawaited(_resumePendingPaperReset());
      }
      if (snapshot.hasTraded &&
          widget.session.launchStep != ProductLaunchStep.firstTrade &&
          widget.session.profile != null &&
          !widget.session.firstTradeComplete) {
        await _markFirstTrade();
      }
    } catch (error) {
      if (mounted && generation == _portfolioGeneration) {
        setState(() {
          if (error is GuestSessionException &&
              _isTerminalGuestFailure(error.failure)) {
            _guestDeskRecovery = error.failure;
            _portfolioFailure = null;
          } else {
            _portfolioFailure = error is PaperOrderException
                ? error.failure
                : PaperOrderFailure.unavailable;
          }
        });
      }
    } finally {
      if (generation == _portfolioGeneration) {
        _portfolioLoading = false;
        if (mounted) {
          setState(() {});
          _portfolioViewRevision.value++;
        }
        if (_portfolioRefreshQueued) {
          _portfolioRefreshQueued = false;
          unawaited(_refreshPortfolio());
        }
      }
    }
  }

  void _schedulePortfolioValuationExpiry() {
    _portfolioValuationTimer?.cancel();
    final snapshot = _portfolio;
    final binding = _portfolioBinding;
    if (snapshot == null || binding == null) return;
    final now = DateTime.now().toUtc();
    final expiresAt = snapshot.valuation.nextExpiryAfter(now);
    if (expiresAt == null) return;
    _portfolioValuationTimer = Timer(expiresAt.difference(now), () {
      if (!mounted || !_portfolioSession.isCurrent(binding)) return;
      _expirePortfolioValuation();
      unawaited(_refreshPortfolio());
    });
  }

  void _expirePortfolioValuation() {
    final snapshot = _portfolio;
    final binding = _portfolioBinding;
    if (snapshot == null || binding == null) return;
    final current = snapshot.valuation.currentAt(DateTime.now().toUtc());
    if (current.pricedPositionCount == snapshot.valuation.pricedPositionCount) {
      _schedulePortfolioValuationExpiry();
      return;
    }
    if (_portfolioSession.acceptSnapshot(
      binding,
      snapshot.withValuation(current),
    )) {
      if (mounted) setState(() {});
    }
    _schedulePortfolioValuationExpiry();
  }

  void _invalidatePaperIdentity() {
    _dismissIdentityBoundRoutes();
    _career.unbind();
    _missions.unbind();
    _careerDayContext.unbind();
    _reasonPrivacy.unbind();
    _httpOrders?.close();
    _httpPortfolio?.close();
    _httpPaperReset?.close();
    _paperReset?.dispose();
    _httpProductProfile?.close();
    _dailyDesk?.dispose();
    _dailyDesk = null;
    _deskStory?.dispose();
    _deskStory = null;
    _community?.close();
    _community = null;
    _httpReasonSharing?.close();
    _ownReasons?.clear(notify: false);
    _httpOrders = null;
    _httpPortfolio = null;
    _httpPaperReset = null;
    _paperReset = null;
    _httpProductProfile = null;
    _httpReasonSharing = null;
    _ownReasons = null;
    _portfolioValuationTimer?.cancel();
    _portfolioBinding = null;
    _portfolioSession.unbind();
    _latestCompany = null;
    _reasonedOrderIds.clear();
    _paperPrincipalKey = null;
    unawaited(ProductNotificationPermission.setReminder('off'));
    _accountEntryFailed = false;
    _accountEntryRunning = false;
    _forgetPendingPromotion();
    _portfolioFailure = null;
    _portfolioLoading = false;
    _paperOpening = false;
    _portfolioRefreshQueued = false;
    _paperResetApplying = false;
    _portfolioGeneration++;
    if (mounted) setState(() {});
    _syncPaperRepositories();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _usageSharing.dispose();
    widget.account?.removeListener(_realPortfolioChanged);
    ProductNotificationPermission.setOnOpenCareer(null);
    _tradePush?.dispose();
    _careerDateTimer?.cancel();
    _portfolioValuationTimer?.cancel();
    _market?.removeListener(_marketChanged);
    _market?.dispose();
    _marketFacts?.dispose();
    _httpStockFacts?.close();
    _stockFactsTransport?.close();
    _holdingPrices?.close();
    _career.removeListener(_careerChanged);
    _career.dispose();
    _missions.removeListener(_careerChanged);
    _missions.dispose();
    _careerDayContext.removeListener(_careerDayContextChanged);
    _careerDayContext.dispose();
    _reasonPrivacy.removeListener(_reasonPrivacyChanged);
    _reasonPrivacy.dispose();
    _httpOrders?.close();
    _httpPortfolio?.close();
    _httpPaperReset?.close();
    _paperReset?.dispose();
    _httpProductProfile?.close();
    _dailyDesk?.dispose();
    _dailyDesk = null;
    _deskStory?.dispose();
    _deskStory = null;
    _community?.close();
    _community = null;
    _httpReasonSharing?.close();
    _ownReasons?.clear(notify: false);
    _portfolioSession.unbind();
    _portfolioGeneration++;
    _http.close();
    _portfolioViewRevision.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.session,
    builder: (context, _) {
      // Session and repository initialization run while the one-time splash
      // plays. Delay mounting Welcome so its entrance begins when visible.
      if (widget.holdStartupPresentation) return const SizedBox.expand();
      final account = widget.account;
      final phase = account?.phase;
      if (account?.signInWaiting == true) {
        return ProductStatePage(
          key: const ValueKey('sign-in-waiting'),
          artwork: const TrimmyLiquidMark(size: 112),
          title: context.l10n.signInWaitingTitle,
          message: context.l10n.signInWaitingBody,
          actions: [
            ProductButton(
              label: context.l10n.signInWaitingOther,
              secondary: true,
              onPressed: account!.signInAnotherWay,
            ),
          ],
        );
      }
      // A provider that did not start says nothing about who this is. Trying to
      // open Trimmy again cannot help, but the wallet or a guest desk can.
      if (_needsAccountChoice && phase != AccountPhase.initializing ||
          account?.signInProviderFailed == true) {
        _entryAccountGateOpen = true;
        return ProductSignInScreen(
          key: const ValueKey('startup-sign-in-gate'),
          controller: account,
          configurationFailed: widget.accountConfigurationFailed,
          entryGate: true,
          onLater: _continueAsGuest,
        );
      }
      // Welcome and the paper note contain no account data. They can open
      // before authentication/profile networking on a fresh installation.
      // Continuing still requires a server-owned desk; never invent progress.
      if (!widget.session.hasSavedLaunchState &&
          !_guestAccessApproved &&
          !_entryAccountGateOpen &&
          widget.session.launchStep == ProductLaunchStep.onboarding &&
          (phase == AccountPhase.initializing || phase == AccountPhase.guest) &&
          _guestRecoveryFailure == null) {
        return _introduction();
      }
      if (account != null) {
        final guestRecovery = _guestRecoveryFailure;
        if (phase == AccountPhase.guest && guestRecovery != null) {
          return GuestDeskRecoveryScreen(
            failure: guestRecovery,
            onSignIn: account.canSignIn
                ? () => _openSignIn(expiredGuestRecovery: true)
                : null,
            onStartNew: _startNewGuestDesk,
          );
        }
        final bound =
            _paperPrincipalKey != null &&
            widget.session.remoteBoundTo(_paperPrincipalKey!);
        final loading =
            phase == AccountPhase.initializing ||
            phase == AccountPhase.connecting ||
            _paperOpening ||
            widget.session.remoteLoading;
        if (!bound || !widget.session.remoteProfileUsable) {
          return _ProductProfileUnavailable(
            loading: loading,
            message: loading
                ? null
                : widget.session.loadIssue?.message(context.l10n) ??
                      context.l10n.appProfileUnavailable,
            onRetry: _retryProductProfile,
          );
        }
        if (phase == AccountPhase.active &&
            account.hasPreservedGuestDesk &&
            !_preservedGuestNoticeAcknowledged) {
          return GuestDeskPreservedScreen(
            expired: account.hasExpiredGuestDesk,
            onContinue: () =>
                setState(() => _preservedGuestNoticeAcknowledged = true),
          );
        }
      }
      if (_signedIn &&
          _skipIntroAfterAuth &&
          widget.session.launchStep != ProductLaunchStep.app) {
        if (!_accountEntryRunning && !_accountEntryFailed) {
          _accountEntryRunning = true;
          WidgetsBinding.instance.addPostFrameCallback(
            (_) => _completeSignedInEntry(),
          );
        }
        return _ProductProfileUnavailable(
          loading: !_accountEntryFailed,
          message: _accountEntryFailed
              ? context.l10n.appAccountEntryFailed
              : null,
          onRetry: () async {
            setState(() => _accountEntryFailed = false);
          },
        );
      }
      if (widget.session.launchStep == ProductLaunchStep.app &&
          !_catalogRequested) {
        _catalogRequested = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) unawaited(_market?.loadCatalog());
        });
      }
      final profile = widget.session.profile;
      _recordLaunchStep(widget.session.launchStep);
      return switch (widget.session.launchStep) {
        ProductLaunchStep.onboarding => _introduction(),
        ProductLaunchStep.firstTrade => _firstTradePage(),
        ProductLaunchStep.firstPosition ||
        ProductLaunchStep.dayOne ||
        ProductLaunchStep.saveDesk => _firstStockFollowup(),
        ProductLaunchStep.app => _shell(profile!),
      };
    },
  );

  /// Each first-run step after the introduction, the first time this install
  /// reaches it (the introduction records its own two).
  /// "Share usage data" as Settings shows it; null until the scope is read.
  final _usageSharing = ValueNotifier<bool?>(null);

  ProductLaunchStep? _lastLaunchStep;
  void _recordLaunchStep(ProductLaunchStep step) {
    if (step == _lastLaunchStep) return;
    _lastLaunchStep = step;
    final usage = UsageScope.of(context);
    final mapped = switch (step) {
      ProductLaunchStep.onboarding => null,
      ProductLaunchStep.firstTrade => events.OnboardingStep.firstTrade,
      ProductLaunchStep.firstPosition => events.OnboardingStep.celebration,
      ProductLaunchStep.dayOne => events.OnboardingStep.nextMove,
      ProductLaunchStep.saveDesk => events.OnboardingStep.gate,
      ProductLaunchStep.app => events.OnboardingStep.home,
    };
    if (mapped == null || usage.recorder == null) return;
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => usage.once(events.ProductEvent.onboardingStep(mapped)),
    );
  }

  Future<void> _continueAsGuest() async {
    if (_acceptingGuest) return;
    UsageScope.of(
      context,
    ).track(events.ProductEvent.gateChoice(events.GateChoice.guest));
    _acceptingGuest = true;
    try {
      if (!await widget.preferences.setBool(guestChoiceKey, true)) {
        throw StateError('GUEST_CHOICE_NOT_SAVED');
      }
      if (mounted) {
        setState(() {
          _guestAccessApproved = true;
          _entryAccountGateOpen = false;
        });
        widget.account?.continueAsGuest();
      }
    } catch (_) {
      if (mounted) _message(context.l10n.appGuestChoiceNotSaved);
    } finally {
      _acceptingGuest = false;
    }
  }

  Future<void> _startFirstStockFollowup() async {
    final generation = _portfolioGeneration;
    final principal = _paperPrincipalKey ?? 'local';
    if (_career.summary?.firstConfirmedBuy == null && _latestReceipt == null) {
      await _career.refresh();
    }
    if (!mounted || generation != _portfolioGeneration) {
      throw StateError('INTRODUCTION_PRINCIPAL_CHANGED');
    }
    final orderId =
        _career.summary?.firstConfirmedBuy?.orderId ?? _latestReceipt?.orderId;
    if (orderId == null) throw StateError('CONFIRMED_ORDER_REQUIRED');
    await FirstStockFollowup.acknowledgeCelebration(
      widget.preferences,
      principal,
      orderId,
    );
    if (!mounted || generation != _portfolioGeneration) {
      throw StateError('INTRODUCTION_PRINCIPAL_CHANGED');
    }
    await widget.session.markFirstTradeComplete();
    if (mounted) setState(() {});
  }

  Widget _firstStockFollowup() {
    final first = _career.summary?.firstConfirmedBuy;
    final receipt = _latestReceipt;
    final company = first == null
        ? _latestCompany
        : _knownCompany(first.assetId);
    final symbol = first?.symbol ?? company?.symbol;
    final shares = first?.displayQuantity ?? receipt?.filledShares;
    if (symbol == null || shares == null) {
      return _CareerUnavailable(
        loading: _career.loading,
        onRetry: _retryFirstPositionEvidence,
      );
    }
    final principal = _paperPrincipalKey ?? 'local';
    return FirstStockFollowup(
      key: ValueKey('first-stock-setup:$principal'),
      preferences: widget.preferences,
      principal: principal,
      name: company?.name ?? symbol,
      symbol: symbol,
      shares: shares,
      logoUrl: company?.logoUrl,
      orderId: first?.orderId ?? receipt?.orderId,
      amount: receipt?.filledPaper,
      initialStep: widget.session.launchStep == ProductLaunchStep.saveDesk
          ? 2
          : widget.session.launchStep == ProductLaunchStep.dayOne
          ? 1
          : 0,
      onCelebrationContinue: _startFirstStockFollowup,
      syncPreferences: widget.account?.syncReminderPreferences,
      onFinish: (addMoney) async {
        await widget.session.finishIntroduction();
        if (mounted && addMoney) await _openFunding();
      },
    );
  }

  Future<void> _retryFirstPositionEvidence() async {
    await Future.wait<void>([_career.refresh(), _retryPaperDesk()]);
  }

  String? _workdayLanguage;
  bool _workdayLanguageSeen = false;

  /// The workday language the API serves for an app language; English
  /// (and anything else) asks for none.
  static String? _workdayLanguageFor(Locale? locale) =>
      switch (locale?.languageCode) {
        'es' => 'es',
        'pt' => 'pt',
        'fr' => 'fr',
        _ => null,
      };

  void _ensureDailyDesk() {
    final account = widget.account;
    if (_dailyDesk != null ||
        account == null ||
        _paperPrincipalKey == null ||
        _httpOrders == null) {
      return;
    }
    final api = PracticeAccountConfig.fromEnvironment().apiUri;
    if (api == null) return;
    final controller = WorkdayController(
      WorkdayRepository(
        api,
        account.paperAuthorization,
        language: () => _workdayLanguage,
      ),
    );
    _dailyDesk = controller;
    controller.addListener(_syncReminder);
    controller.addListener(_syncDeskStory);
    scheduleMicrotask(controller.refresh);
  }

  /// A day with no workday offers the short desk story instead; any other
  /// day lets it go.
  void _syncDeskStory() {
    final closed = _dailyDesk?.journey?.scheduleState == 'closed';
    if (!closed) {
      final story = _deskStory;
      if (story == null) return;
      _deskStory = null;
      story.dispose();
      if (mounted) setState(() {});
      return;
    }
    final account = widget.account;
    final api = PracticeAccountConfig.fromEnvironment().apiUri;
    if (_deskStory != null || account == null || api == null) return;
    final story = DailyDeskController(
      DailyDeskRepository(
        api,
        account.paperAuthorization,
        language: () => _workdayLanguage,
      ),
    );
    _deskStory = story;
    scheduleMicrotask(story.refresh);
    if (mounted) setState(() {});
  }

  Future<void> _openDeskStory() async {
    final story = _deskStory;
    if (story?.shift == null || _deskStoryOpening) return;
    _deskStoryOpening = true;
    final generation = _portfolioGeneration;
    try {
      await Navigator.of(context).push<bool>(
        MaterialPageRoute(
          builder: (_) => DailyDeskScreen(
            controller: story!,
            onCompleted: () async {
              if (!mounted || generation != _portfolioGeneration) return;
              await _career.refresh();
            },
          ),
        ),
      );
    } finally {
      _deskStoryOpening = false;
    }
  }

  Future<void> _openDailyDesk(String assignmentId) async {
    final controller = _dailyDesk;
    final work = controller?.journey?.find(assignmentId);
    if (work == null) return;
    if (work.ordinal >= 1 && work.ordinal <= 500) {
      UsageScope.of(context).track(
        events.ProductEvent.workdayOpen(
          ordinal: work.ordinal,
          resumed: work.step > 0 || work.draft.isNotEmpty,
        ),
      );
    }
    final generation = _portfolioGeneration;
    // A filed workday says "Back to the street": closing it returns to
    // Career, as the button promises.
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => WorkdayScreen(
          assignmentId: assignmentId,
          controller: controller!,
          onCompleted: () async {
            if (!mounted || generation != _portfolioGeneration) return;
            await Future.wait([_career.refresh(), _missions.refresh()]);
          },
        ),
      ),
    );
  }

  Widget _shell(OnboardingProfile profile) {
    final l10n = context.l10n, formats = context.formats;
    _ensureDailyDesk();
    final realTotal = realTotalBalance(widget.account, _holdingPrice, formats);
    if (_reminderCareerPending) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted ||
            !_reminderCareerPending ||
            _needsAccountChoice ||
            widget.session.launchStep != ProductLaunchStep.app) {
          return;
        }
        final shell = _shellKey.currentState;
        if (shell == null) return;
        _reminderCareerPending = false;
        Navigator.of(context).popUntil((route) => route.isFirst);
        shell.select(ProductTab.floor);
      });
    }
    return ProductShell(
      key: _shellKey,
      onTabChanged: _productTabChanged,
      desk: !_realMoney && _portfolio == null && _latestReceipt == null
          ? _PaperDeskUnavailable(
              message: _paperDeskMessage(l10n),
              loading:
                  _portfolioLoading ||
                  _paperAccountPhase == AccountPhase.initializing ||
                  _paperAccountPhase == AccountPhase.connecting,
              onRetry: _retryPaperDesk,
            )
          : DeskScreen(
              snapshot: _deskSnapshot(profile),
              real: _realMoney,
              onSwitchMode: _switchMoneyMode,
              realBalance:
                  realTotal?.total ?? realCashBalance(widget.account, formats),
              realBalanceLabel: realTotal == null
                  ? null
                  : l10n.appRealBalanceLabel,
              realSolBalance: realSolBalance(widget.account, formats),
              realBalanceNote:
                  widget.account?.portfolioState?.portfolioIsFresh != true
                  ? l10n.appRealBalanceUpdating
                  : realTotal == null
                  ? l10n.appRealBalanceUsdcAvailable
                  : l10n.appRealBalanceSplit(realTotal.cash, realTotal.stocks),
              realHoldings: RealHoldings(
                account: widget.account,
                logoForAsset: (holding) =>
                    _knownCompany(holding.assetId)?.logoUrl,
                nameForAsset: (holding) =>
                    _liveCapabilities?.forMint(holding.mint)?.name,
                priceForHolding: _holdingPrice,
                onAddMoney: _openFunding,
                onAsset: (holding) => unawaited(
                  _openAssetId(holding.assetId, variantMint: holding.mint),
                ),
                onExplore: _openFastBuy,
              ),
              dailyDesk: _dailyDesk == null
                  ? null
                  : WorkdayEntry(
                      controller: _dailyDesk!,
                      onOpen: _openDailyDesk,
                    ),
              persona: profile.persona,
              statusMessage: _realMoney
                  ? null
                  : _portfolioFailure != null && _career.stale
                  ? l10n.appDeskStaleBoth
                  : _portfolioFailure != null
                  ? l10n.appDeskStalePaper
                  : _career.stale
                  ? l10n.appCareerStale
                  : null,
              onRetry: _portfolioFailure == null && !_career.stale
                  ? null
                  : () {
                      unawaited(_retryPaperDesk());
                      unawaited(_career.refresh());
                    },
              onOpenMarket: () =>
                  _shellKey.currentState?.select(ProductTab.market),
              onFastBuy: _openFastBuy,
              onOpenCareer: () =>
                  _shellKey.currentState?.select(ProductTab.floor),
              onChoosePersona: profile.persona == null ? _openPersona : null,
              onOpenProfile: () =>
                  _shellKey.currentState?.select(ProductTab.profile),
              onSignIn: _signedIn ? null : _openSignIn,
              onAddMoney: _openFunding,
              onSendMoney: _realMoney && _signedIn ? _openSend : null,
              onOpenHolding: (holding) =>
                  unawaited(_openAssetId(holding.assetId)),
              onOpenPortfolio: _openHistory,
              onInbox: _signedIn
                  ? () => _openCommunity(scope: 'notifications')
                  : null,
              onRefresh: () async {
                await Future.wait([
                  if (_dailyDesk != null) _dailyDesk!.refresh(),
                  if (_realMoney)
                    _refreshRealPortfolio()
                  else
                    _retryPaperDesk(),
                  _career.refresh(),
                  _missions.refresh(),
                ]);
                if (mounted) setState(() => _communityEpoch++);
              },
              activity: _realMoney
                  ? null
                  : DeskActivity(
                      key: ValueKey(
                        'desk-activity-$_paperPrincipalKey-$_communityEpoch',
                      ),
                      orders: _portfolio?.recentOrders ?? const [],
                      community: _community,
                      onCommunity: _signedIn ? _openCommunity : _openSignIn,
                      onOpenAsset: (id) => unawaited(_openAssetId(id)),
                    ),
            ),
      market: _marketPage(),
      floor: FloorScreen(
        key: ValueKey('career-${_career.principalKey}'),
        dailyDesk: _dailyDesk == null
            ? null
            : CareerWorld(controller: _dailyDesk!, onOpen: _openDailyDesk),
        banner: _deskStory == null
            ? null
            : DailyDeskEntry(
                controller: _deskStory!,
                onOpen: _openDeskStory,
                spacing: 0,
              ),
        personaId: profile.persona?.id,
        principalKey: _career.principalKey,
        activityWeekLoader: _career.activityWeek,
        signedIn: _signedIn,
        career: _career.summary,
        careerLoading: _career.loading && !_career.hasConfirmedSummary,
        careerMessage: _careerStatusMessage(l10n),
        missions: _coherentMissionBoard,
        missionsLoading: _missions.loading && !_missions.hasConfirmedBoard,
        missionsMessage: _missionsStatusMessage(l10n),
        onRetryCareer: _career.failure == null ? null : _refreshCareer,
        onRetryMissions: _missions.failure == null && !_careerMissionMismatch
            ? null
            : _refreshCareer,
        onOpenMission:
            _career.stale || _missions.stale || _careerMissionMismatch
            ? null
            : _openCareerMission,
        promotion: _missions.lastPromotion,
        promotionLoading: _promotionPreparing || _missions.promoting,
        onPromote: _career.stale || _missions.stale ? null : _promoteCareer,
        onSignIn: _signedIn
            ? () => _message(context.l10n.appDeskAlreadySaved)
            : _openSignIn,
        onOpenMarket: () => _shellKey.currentState?.select(ProductTab.market),
      ),
      profile: ProfileScreen(
        handle: profile.handle ?? '',
        persona: profile.persona?.label(l10n) ?? '',
        signedIn: _signedIn,
        career: _career.summary,
        careerMessage: _careerStatusMessage(l10n),
        onRetryCareer: () => unawaited(_career.refresh()),
        onSettings: _openSettings,
        onSignIn: _openSignIn,
        onChangePersona: _openPersona,
        onOpenCareer: () => _shellKey.currentState?.select(ProductTab.floor),
      ),
    );
  }

  Widget _firstTradePage() {
    final generation = _portfolioGeneration;
    final principalKey = _paperPrincipalKey;
    final repository = _httpOrders;
    return FirstPaperTradePage(
      key: ValueKey('first-paper-trade:$principalKey'),
      companies: _market?.starterCompanies ?? const [],
      repository: _paperDeskReady ? repository : null,
      availablePaper: _portfolio?.cashPaper,
      clientOrderId: paperUuidV4,
      loading:
          _market?.starterStatus == MarketPageStatus.loading ||
          _portfolioLoading,
      message: !_paperDeskReady
          ? _paperDeskMessage(context.l10n)
          : _market?.starterIssue?.message(context.l10n),
      onRetry: () async {
        await Future.wait<void>([
          if (_market != null) _market!.loadStarterPicks(),
          _retryPaperDesk(),
        ]);
      },
      onConfirmed: (receipt) {
        UsageScope.of(context).once(
          events.ProductEvent.onboardingStep(events.OnboardingStep.firstOrder),
        );
        final company = _knownCompany(receipt.assetId);
        if (company == null) return;
        _orderConfirmed(
          company,
          receipt,
          generation: generation,
          principalKey: principalKey,
          repository: repository,
        );
      },
      onFinished: _startFirstStockFollowup,
      onExit: () {
        UsageScope.of(context).track(
          events.ProductEvent.onboardingSkip(events.OnboardingStep.firstTrade),
        );
        return widget.session.skipIntroduction();
      },
    );
  }

  Widget _marketPage({bool firstTrade = false}) {
    final market = _market;
    if (market == null) {
      return const Scaffold(body: Center(child: TrimmyLiquidMark(size: 112)));
    }
    return FoundationMarketPage(
      companies: market.companies,
      searchGateway: market.search,
      recents: market.recents,
      following: widget.account?.followedStocksController,
      initialList: MarketList.all,
      resolveCompany: market.findCompany,
      onSignIn: _openSignIn,
      total: market.total,
      hasMore: market.hasMore,
      loadingMore: market.loadingMore,
      loadMoreMessage: market.loadMoreIssue?.message(context.l10n),
      onLoadMore: market.loadMore,
      status: market.status,
      statusMessage: market.issue?.message(context.l10n),
      onRetry: () async {
        await market.loadCatalog();
        await _retryPaperDesk();
      },
      onRefresh: () async {
        await market.loadCatalog();
        await _retryPaperDesk();
      },
      intro: firstTrade
          ? _FirstTradePrompt(
              ready: _paperDeskReady,
              message: _paperDeskMessage(context.l10n),
              onRetry: _retryPaperDesk,
            )
          : null,
      onOpenCompany: _openCompany,
      realMoney: _realMoney,
      liveCapabilities: _liveCapabilities,
    );
  }

  Future<void> _switchMoneyMode() async {
    final mode = MoneyModeScope.of(context);
    if (mode == null) return;
    if (!mode.real && !_signedIn) await _openSignIn();
    if (!mounted || !_signedIn) return;
    ReviewFeedback.shared.press(selection: true);
    await mode.select(!mode.real);
    if (mode.real) {
      unawaited(_refreshLiveCapabilities());
      unawaited(_refreshRealPortfolio());
    }
  }

  /// Sending USDC, SOL or a stock token to another Solana wallet.
  Future<void> _openSend() async {
    if (!_realMoney || !_signedIn || widget.account == null) return;
    UsageScope.of(
      context,
    ).track(events.ProductEvent.moneyAction(events.MoneyAction.sendOpen));
    final account = widget.account;
    final generation = _portfolioGeneration;
    final origin = PracticeAccountConfig.fromEnvironment().apiUri;
    if (origin == null) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      // A drag closes a sheet past its PopScope, even while a send or an
      // order is being confirmed. These sheets close with their own buttons.
      enableDrag: false,
      // A typed address and amount are not lost to a stray tap outside.
      isDismissible: false,
      useSafeArea: true,
      backgroundColor: Colors.white,
      shape: productSquircle(30),
      clipBehavior: Clip.antiAlias,
      builder: (sheet) => FractionallySizedBox(
        heightFactor: .91,
        child: SendMoneyFlow(
          account: widget.account!,
          origin: origin,
          nameFor: (mint) => _liveCapabilities?.forMint(mint)?.name,
          onBack: () => Navigator.pop(sheet),
        ),
      ),
    );
    if (mounted &&
        identical(account, widget.account) &&
        generation == _portfolioGeneration &&
        _signedIn &&
        _realMoney) {
      await _refreshRealPortfolio();
    }
  }

  Future<void> _openLiveAsset(
    MarketCompany company, {
    required String? variantMint,
    bool sell = false,
  }) async {
    if (!_realMoney || !_signedIn || widget.account == null) return;
    final account = widget.account;
    final generation = _portfolioGeneration;
    final origin = PracticeAccountConfig.fromEnvironment().apiUri;
    if (origin == null) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      enableDrag: false,
      useSafeArea: true,
      backgroundColor: Colors.white,
      shape: productSquircle(30),
      clipBehavior: Clip.antiAlias,
      builder: (sheet) => FractionallySizedBox(
        heightFactor: .91,
        child: LiveOrderFlow(
          account: widget.account!,
          origin: origin,
          company: company,
          variantMint: variantMint,
          initialSell: sell,
          onBack: () => Navigator.pop(sheet),
          onAddMoney: _openFunding,
        ),
      ),
    );
    if (mounted &&
        identical(account, widget.account) &&
        generation == _portfolioGeneration &&
        _signedIn &&
        _realMoney) {
      await _refreshRealPortfolio();
    }
  }

  Future<void> _openFunding() async {
    if (!_signedIn) await _openSignIn();
    if (!mounted || !_signedIn || widget.account == null) return;
    final mode = MoneyModeScope.of(context);
    UsageScope.of(
      context,
    ).track(events.ProductEvent.moneyAction(events.MoneyAction.addMoneyOpen));
    if (mode != null && !mode.real) await mode.select(true);
    if (!mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.white,
      shape: productSquircle(30),
      builder: (_) => FundWalletSheet(account: widget.account!),
    );
    if (mounted) await _refreshRealPortfolio();
  }

  Future<void> _openFastBuy() async {
    final market = _market;
    if (market == null) return;
    if (!_realMoney && (_httpOrders == null || _portfolio == null)) {
      await _retryPaperDesk();
    }
    if (!mounted) return;
    if (!_realMoney &&
        (_httpOrders == null || _portfolio == null || _paperResetApplying)) {
      _message(context.l10n.appDeskReconnecting);
      return;
    }
    final generation = _portfolioGeneration;
    final principalKey = _paperPrincipalKey;
    final repository = _httpOrders;
    UsageScope.of(
      context,
    ).track(events.ProductEvent.moneyAction(events.MoneyAction.fastBuyOpen));
    ReviewFeedback.shared.press();
    await showModalBottomSheet<PaperOrderReceipt>(
      context: context,
      isScrollControlled: true,
      enableDrag: false,
      useSafeArea: true,
      backgroundColor: Colors.white,
      showDragHandle: false,
      shape: productSquircle(30),
      clipBehavior: Clip.antiAlias,
      builder: (context) => Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: FractionallySizedBox(
          heightFactor: .91,
          child: MediaQuery.removeViewInsets(
            context: context,
            removeBottom: true,
            child: FastBuySheet(
              gateway: market.search,
              loadTradeable: _realMoney ? _tradeableFastBuyAssets : null,
              openTradeable: _realMoney ? _openTradeableAsset : null,
              companies: market.companies.isEmpty
                  ? market.starterCompanies
                  : market.companies,
              orderBuilder: (company, back) =>
                  _realMoney && widget.account != null
                  ? LiveOrderFlow(
                      account: widget.account!,
                      origin: PracticeAccountConfig.fromEnvironment().apiUri!,
                      company: company,
                      variantMint: company.primaryVariant?.mint,
                      onBack: back,
                      onAddMoney: _openFunding,
                    )
                  : PaperOrderFlow(
                      key: ValueKey('fast-buy-${company.assetId}'),
                      company: company,
                      side: PaperOrderSide.buy,
                      repository: _orders,
                      clientOrderId: paperUuidV4,
                      availablePaper:
                          _latestReceipt?.cashAfterPaper ??
                          _portfolio?.cashPaper ??
                          '0',
                      availableShares:
                          _portfolio
                              ?.positionFor(
                                company.assetId,
                                variantMint: company.primaryVariant?.mint,
                              )
                              ?.quantity ??
                          '0',
                      referencePrice: company.priceUsd,
                      onBackToSearch: back,
                      reasonCaptureAvailable: _paperDeskReady,
                      onConfirmed: (receipt) => _orderConfirmed(
                        company,
                        receipt,
                        generation: generation,
                        principalKey: principalKey,
                        repository: repository,
                      ),
                      onReasonSaved: (saved) => _reasonSaved(
                        saved,
                        generation: generation,
                        principalKey: principalKey,
                        repository: repository,
                      ),
                    ),
            ),
          ),
        ),
      ),
    );
    if (mounted && generation == _portfolioGeneration && _realMoney) {
      await _refreshRealPortfolio();
    }
  }

  Future<void> _openCompany(
    MarketCompany company, {
    String? variantMint,
  }) async {
    if (_realMoney) unawaited(_refreshLiveCapabilities());
    final generation = _portfolioGeneration;
    final principalKey = _paperPrincipalKey;
    final orderRepository = _httpOrders;
    // The Real mode token chosen on this page. It starts on the token the
    // caller named, such as a holding, or else on the most liquid one.
    final chosenMint = ValueNotifier<String?>(variantMint);
    final route = MaterialPageRoute<PaperOrderReceipt>(
      builder: (_) => ListenableBuilder(
        listenable: Listenable.merge([_portfolioViewRevision, chosenMint]),
        builder: (context, _) {
          // Keep an already-open asset route aligned with mode changes made in Settings.
          final l10n = context.l10n;
          final mode = MoneyModeScope.of(context);
          final real = _realMoney;
          final caps = _liveCapabilities;
          final variants = real && caps != null
              ? caps.variantsFor(company)
              : const <LiveTradingAsset>[];
          // Every token of this company, tradeable first, the rest with why.
          final options = real && caps != null
              ? caps.optionsFor(company)
              : const <LiveVariantOption>[];
          final liveAsset =
              variants.where((v) => v.mint == chosenMint.value).firstOrNull ??
              variants.firstOrNull;
          final selectedCompany = real && liveAsset != null
              ? company.withVariant(liveAsset.mint)
              : company;
          final liveHolding = realWalletHoldings(widget.account)
              ?.holdingForMint(
                liveAsset?.mint ?? company.primaryVariant?.mint ?? '',
              );
          final primaryMint = selectedCompany.primaryVariant?.mint;
          final receipt =
              _latestReceipt?.assetId == company.assetId &&
                  _latestReceipt?.variantMint == primaryMint
              ? _latestReceipt
              : null;
          final persisted = _portfolio?.positionFor(
            company.assetId,
            variantMint: company.primaryVariant?.mint,
          );
          final position = receipt != null
              ? pendingMarketPosition(receipt)
              : persisted == null
              ? null
              : confirmedMarketPosition(
                  portfolio: _portfolio!,
                  position: persisted,
                  now: DateTime.now().toUtc(),
                );
          return CompanyStockPage(
            details: MarketStockDetails(
              company: selectedCompany,
              position: _realMoney ? null : position,
              versions: company.asset.variants
                  .map((variant) => _version(variant, l10n))
                  .toList(),
            ),
            orderRepository: _orders,
            clientOrderId: paperUuidV4,
            availablePaper:
                _latestReceipt?.cashAfterPaper ?? _portfolio?.cashPaper ?? '0',
            availableShares: _realMoney
                ? liveHolding == null
                      ? '0'
                      : liveDecimal(
                          liveHolding.availableToTradeRaw,
                          liveHolding.decimals,
                        )
                : receipt?.positionShares ?? persisted?.quantity ?? '0',
            realPositionLabel: liveHolding == null
                ? null
                : '${context.formats.number(liveGroupedDecimal(liveHolding.displayAmount ?? liveHolding.rawTokenUnits))} ${liveHolding.symbol}',
            onRetryTrading: _realMoney && _liveCapabilitiesFailed
                ? () => unawaited(_refreshLiveCapabilities())
                : null,
            variantChoices: options.length > 1
                ? [
                    for (final option in options)
                      StockVariantChoice(
                        mint: option.mint,
                        label: option.label,
                        tradeable: option.tradeable,
                        reason: option.reason,
                        marketNote: switch (option.asset?.market) {
                          final market?
                              when !market.open || market.usSessions =>
                            market.label(
                              DateTime.now(),
                              context.l10n,
                              context.formats,
                            ),
                          _ => null,
                        },
                        marketOpen: option.asset?.marketOpen ?? true,
                      ),
                  ]
                : const [],
            onSelectVariant: (mint) => chosenMint.value = mint,
            // Leaving Real mode is the person's own choice, made here.
            onPracticeInPaper:
                real &&
                    mode != null &&
                    caps?.enabled == true &&
                    liveAsset == null
                ? () async {
                    await mode.select(false);
                    if (mounted) _message(this.context.l10n.appSwitchedToPaper);
                  }
                : null,
            recentOrders: _realMoney
                ? const []
                : _portfolio?.recentOrders ?? const [],
            researchController: _market!.controller,
            factsController: _marketFacts,
            following: widget.account?.followedStocksController,
            reasonSharing: _httpReasonSharing,
            ownReasons: _ownReasons,
            reasonPrivacy: _reasonPrivacy.bound ? _reasonPrivacy : null,
            relationships: widget.account?.relationshipsController,
            onOpenSettings: () => unawaited(_openSettings()),
            onOrderConfirmed: (confirmed) => _orderConfirmed(
              company,
              confirmed,
              generation: generation,
              principalKey: principalKey,
              repository: orderRepository,
            ),
            onReasonSaved: (saved) => _reasonSaved(
              saved,
              generation: generation,
              principalKey: principalKey,
              repository: orderRepository,
            ),
            reasonCaptureAvailable: _paperDeskReady,
            onRealTrade: real
                ? (side) => _openLiveAsset(
                    selectedCompany,
                    variantMint: liveAsset?.mint,
                    sell: side == PaperOrderSide.sell,
                  )
                : null,
            tradingAvailable: real
                ? caps?.enabled == true && liveAsset != null
                : _paperDeskReady,
            tradingMessage: real
                ? _liveCapabilitiesFailed
                      ? l10n.appTradingCouldNotConnect
                      : caps == null
                      ? l10n.appTradingChecking
                      : !caps.enabled
                      ? l10n.appTradingPaused
                      : liveAsset == null
                      ? options.length == 1
                            ? options.single.reason
                            : l10n.appTradingNotTradeable
                      : null
                : _paperDeskReady
                ? null
                : _paperDeskMessage(l10n),
          );
        },
      ),
    );
    _companyRoute = route;
    PaperOrderReceipt? result;
    try {
      result = await Navigator.of(context).push<PaperOrderReceipt>(route);
    } finally {
      if (identical(_companyRoute, route)) _companyRoute = null;
    }
    if (result != null) {
      _orderConfirmed(
        company,
        result,
        generation: generation,
        principalKey: principalKey,
        repository: orderRepository,
      );
    }
  }

  MarketVersionInfo _version(StockVariant variant, AppLocalizations l10n) =>
      MarketVersionInfo(
        symbol: variant.symbol ?? variant.label ?? variant.variantId,
        issuer: variant.issuer ?? l10n.appVersionIssuerUnavailable,
        mint: variant.mint,
        backingDisclosure: l10n.appVersionBackingUnavailable,
        tradingHours: l10n.appVersionTradingHoursUnavailable,
        status: variant.advisory == null
            ? MarketVersionStatus.unknown
            : switch (variant.advisory!.status) {
                StockAdvisoryStatus.blocked => MarketVersionStatus.paused,
                StockAdvisoryStatus.caution ||
                StockAdvisoryStatus.compromised => MarketVersionStatus.risky,
                StockAdvisoryStatus.unknown => MarketVersionStatus.unknown,
              },
      );

  void _orderConfirmed(
    MarketCompany company,
    PaperOrderReceipt receipt, {
    required int generation,
    required String? principalKey,
    required HttpPaperOrderRepository? repository,
  }) {
    if (!_ownsPaperIdentity(
          generation: generation,
          principalKey: principalKey,
          repository: repository,
        ) ||
        receipt.assetId != company.assetId ||
        receipt.variantMint != company.primaryVariant?.mint ||
        receipt.side != PaperOrderSide.buy &&
            receipt.side != PaperOrderSide.sell) {
      return;
    }
    if (!_portfolioSession.acceptReceipt(_portfolioBinding, receipt)) return;
    setState(() {
      _latestCompany = company;
    });
    if (widget.session.launchStep != ProductLaunchStep.firstTrade &&
        !widget.session.firstTradeComplete) {
      unawaited(_markFirstTrade());
    }
    unawaited(_refreshPortfolio());
    unawaited(_career.refresh());
    unawaited(_missions.refresh());
  }

  bool _ownsPaperIdentity({
    required int generation,
    required String? principalKey,
    required HttpPaperOrderRepository? repository,
  }) =>
      mounted &&
      principalKey != null &&
      generation == _portfolioGeneration &&
      principalKey == _paperPrincipalKey &&
      identical(repository, _httpOrders);

  void _reasonSaved(
    PaperReasonReceipt saved, {
    required int generation,
    required String? principalKey,
    required HttpPaperOrderRepository? repository,
  }) {
    if (!_ownsPaperIdentity(
      generation: generation,
      principalKey: principalKey,
      repository: repository,
    )) {
      return;
    }
    _reasonedOrderIds.add(saved.orderId);
    _ownReasons?.invalidate(
      assetId: saved.assetId,
      variantMint: saved.variantMint,
    );
    unawaited(_career.refresh());
    unawaited(_missions.refresh());
  }

  void _dismissIdentityBoundRoutes() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      Navigator.maybeOf(context)?.popUntil((candidate) => candidate.isFirst);
    });
  }

  void _dismissTradingRoutes() {
    final companyRoute = _companyRoute;
    final reasonRoute = _reasonRoute;
    if (companyRoute == null && reasonRoute == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          !identical(companyRoute, _companyRoute) ||
          !identical(reasonRoute, _reasonRoute)) {
        return;
      }
      Navigator.maybeOf(context)?.popUntil((candidate) => candidate.isFirst);
    });
  }

  void _acceptRouteIdentity(AccountPhase phase, String principalKey) {
    final next = '${phase.name}:$principalKey';
    final previous = _routeIdentity;
    _routeIdentity = next;
    if (previous != null && previous != next) {
      _dismissIdentityBoundRoutes();
    }
  }

  void _productTabChanged(ProductTab tab) {
    UsageScope.of(context).track(
      events.ProductEvent.tabView(switch (tab) {
        ProductTab.desk => events.ProductTab.desk,
        ProductTab.market => events.ProductTab.market,
        ProductTab.floor => events.ProductTab.career,
        ProductTab.profile => events.ProductTab.profile,
      }),
    );
    if (_dailyDesk != null) unawaited(_dailyDesk!.refresh());
    if (tab == ProductTab.desk) {
      if (_realMoney) unawaited(_refreshRealPortfolio());
      unawaited(_refreshPortfolio());
      unawaited(_career.refresh());
      unawaited(_missions.refresh());
      return;
    }
    if (tab == ProductTab.floor || tab == ProductTab.profile) {
      unawaited(_career.refresh());
      unawaited(_missions.refresh());
    }
  }

  void _refreshCareer() {
    unawaited(_career.refresh());
    unawaited(_missions.refresh());
  }

  void _openCareerMission(CareerMission mission) {
    if (_realMoney) {
      showModalBottomSheet<void>(
        context: context,
        backgroundColor: Colors.white,
        shape: productSquircle(30),
        builder: (sheet) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  sheet.l10n.appRealMissionTitle,
                  style: Theme.of(sheet).textTheme.headlineMedium,
                ),
                const SizedBox(height: 12),
                Text(sheet.l10n.appRealMissionBody),
                const SizedBox(height: 24),
                FilledButton(
                  onPressed: () async {
                    Navigator.pop(sheet);
                    await MoneyModeScope.of(context)?.select(false);
                    if (mounted) _openCareerMission(mission);
                  },
                  child: Text(sheet.l10n.appRealMissionButton),
                ),
              ],
            ),
          ),
        ),
      );
      return;
    }
    if (_career.stale ||
        _missions.stale ||
        mission.status != CareerMissionStatus.ready) {
      return;
    }
    final currentMission = _coherentMissionBoard?.missions
        .where((candidate) => candidate.id == mission.id)
        .firstOrNull;
    if (currentMission?.status != CareerMissionStatus.ready) return;
    if (mission.id == CareerMissionId.writeAReason) {
      if (_reasonedOrderIds.isNotEmpty) {
        _message(context.l10n.appReasonBeingChecked);
        unawaited(_missions.refresh());
        return;
      }
      final portfolio = _portfolio;
      if (!_paperDeskReady || portfolio == null) {
        _message(context.l10n.appReasonNeedsPaperDesk);
        unawaited(_retryPaperDesk());
        return;
      }
      final target =
          selectPaperReasonTarget(
            portfolio: portfolio,
            firstConfirmedBuy: _career.summary?.firstConfirmedBuy,
            excludedOrderIds: _reasonedOrderIds,
          ) ??
          _pendingBuyReasonTarget(portfolio);
      if (target == null) {
        _shellKey.currentState?.select(ProductTab.market);
        _message(context.l10n.appReasonNeedsPaperBuy);
        return;
      }
      unawaited(_openPaperReason(target));
      return;
    }
    _shellKey.currentState?.select(ProductTab.market);
  }

  PaperReasonTarget? _pendingBuyReasonTarget(PaperPortfolioSnapshot portfolio) {
    final receipt = _latestReceipt;
    if (receipt == null ||
        receipt.side != PaperOrderSide.buy ||
        !_positive(receipt.positionShares) ||
        _reasonedOrderIds.contains(receipt.orderId) ||
        portfolio.revision >= receipt.accountRevision) {
      return null;
    }
    return PaperReasonTarget(
      orderId: receipt.orderId,
      assetId: receipt.assetId,
      variantMint: receipt.variantMint,
      symbol: receipt.symbol,
      heldShares: receipt.positionShares,
      confirmedAt: receipt.confirmedAt,
    );
  }

  Future<void> _promoteCareer(CareerMission mission) async {
    if (_promotionPreparing || _missions.promoting) return;
    final generation = _portfolioGeneration;
    final principalKey = _paperPrincipalKey;
    final repository = _httpOrders;
    final summary = _career.summary;
    final board = _coherentMissionBoard;
    final eligible = summary == null || board == null
        ? null
        : eligibleCareerPromotion(summary: summary, board: board);
    if (eligible == null ||
        eligible.id != mission.id ||
        eligible.promotesToRank != mission.promotesToRank ||
        principalKey == null ||
        repository == null ||
        _career.stale ||
        _missions.stale) {
      _message(context.l10n.appPromotionRefreshFirst);
      _refreshCareer();
      return;
    }
    final target = eligible.promotesToRank!;
    setState(() => _promotionPreparing = true);
    try {
      final mutationId = await _promotionMutation(
        principalKey: principalKey,
        target: target,
      );
      final currentSummary = _career.summary;
      final currentBoard = _coherentMissionBoard;
      final currentEligible = currentSummary == null || currentBoard == null
          ? null
          : eligibleCareerPromotion(
              summary: currentSummary,
              board: currentBoard,
            );
      if (mutationId == null ||
          currentEligible?.id != mission.id ||
          currentEligible?.promotesToRank != target ||
          !_ownsPaperIdentity(
            generation: generation,
            principalKey: principalKey,
            repository: repository,
          )) {
        if (mounted && mutationId == null) {
          _message(context.l10n.appPromotionNotPrepared);
        } else if (mounted && currentEligible == null) {
          _message(context.l10n.appPromotionCareerChanged);
        }
        return;
      }
      final receipt = await _missions.promote(
        CareerPromotionCommand(mutationId: mutationId, targetRank: target),
      );
      if (!_ownsPaperIdentity(
            generation: generation,
            principalKey: principalKey,
            repository: repository,
          ) ||
          receipt == null) {
        return;
      }
      _completePendingPromotion();
      await _career.refresh();
      if (!mounted ||
          !_ownsPaperIdentity(
            generation: generation,
            principalKey: principalKey,
            repository: repository,
          )) {
        return;
      }
      final navigator = Navigator.of(context);
      await navigator.push<void>(
        MaterialPageRoute(
          builder: (_) =>
              PromotionMoment(receipt: receipt, onContinue: navigator.pop),
        ),
      );
    } finally {
      if (mounted) setState(() => _promotionPreparing = false);
    }
  }

  Future<String?> _promotionMutation({
    required String principalKey,
    required CareerRank target,
  }) async {
    if (_promotionMutationId != null &&
        _promotionPrincipalKey == principalKey &&
        _promotionTarget == target) {
      return _promotionMutationId!;
    }
    final storageKey =
        'trimmy.product.pending-promotion.v1.$principalKey.${target.name}';
    var mutationId = widget.preferences.getString(storageKey);
    if (mutationId != null) {
      try {
        CareerPromotionCommand(mutationId: mutationId, targetRank: target);
      } on CareerException {
        mutationId = null;
      }
    }
    mutationId ??= paperUuidV4();
    try {
      if (widget.preferences.getString(storageKey) != mutationId &&
          !await widget.preferences.setString(storageKey, mutationId)) {
        return null;
      }
    } catch (_) {
      return null;
    }
    _promotionMutationId = mutationId;
    _promotionPrincipalKey = principalKey;
    _promotionStorageKey = storageKey;
    _promotionTarget = target;
    return mutationId;
  }

  void _completePendingPromotion() {
    final storageKey = _promotionStorageKey;
    _forgetPendingPromotion();
    if (storageKey != null) {
      unawaited(_removePromotionMutation(storageKey));
    }
  }

  Future<void> _removePromotionMutation(String storageKey) async {
    try {
      await widget.preferences.remove(storageKey);
    } catch (_) {
      // Replaying a committed mutation is safe and returns the same receipt.
    }
  }

  void _forgetPendingPromotion() {
    _promotionMutationId = null;
    _promotionPrincipalKey = null;
    _promotionStorageKey = null;
    _promotionTarget = null;
  }

  Future<void> _openPaperReason(PaperReasonTarget target) async {
    final generation = _portfolioGeneration;
    final principalKey = _paperPrincipalKey;
    final repository = _httpOrders;
    if (repository == null || principalKey == null || _reasonRoute != null) {
      _message(context.l10n.appPaperDeskStillOpening);
      return;
    }
    var company = _knownCompany(target.assetId);
    if (company?.logoUrl?.isNotEmpty != true) {
      try {
        company = await _market?.findCompany(target.assetId) ?? company;
      } catch (_) {
        // Comment capture remains available when optional artwork is offline.
      }
    }
    if (!mounted ||
        !_ownsPaperIdentity(
          generation: generation,
          principalKey: principalKey,
          repository: repository,
        ) ||
        _reasonRoute != null) {
      return;
    }
    final route = MaterialPageRoute<PaperReasonReceipt>(
      fullscreenDialog: true,
      builder: (_) => PaperReasonFlow(
        target: target,
        company: company,
        repository: repository,
        mutationId: paperUuidV4,
        onSaved: (saved) => _reasonSaved(
          saved,
          generation: generation,
          principalKey: principalKey,
          repository: repository,
        ),
      ),
    );
    _reasonRoute = route;
    try {
      await Navigator.of(context).push<PaperReasonReceipt>(route);
    } finally {
      if (identical(_reasonRoute, route)) _reasonRoute = null;
      if (_ownsPaperIdentity(
        generation: generation,
        principalKey: principalKey,
        repository: repository,
      )) {
        unawaited(_career.refresh());
        unawaited(_missions.refresh());
      }
    }
  }

  Future<void> _markFirstTrade() async {
    try {
      await widget.session.markFirstTradeComplete();
    } catch (_) {
      if (mounted) _message(context.l10n.appFirstTradeStepNotSaved);
    }
  }

  DeskSnapshot _deskSnapshot(OnboardingProfile profile) {
    final portfolio = _portfolio;
    final receipt = _latestReceipt;
    final career = _career.summary;
    final receiptIsPending = receipt != null;
    if (portfolio?.hasTraded != true && receipt == null) {
      return DeskSnapshot.newRookie(
        handle: profile.handle ?? '',
        wallStreetLine: WallStreetClock.label(DateTime.now(), context.l10n),
        rank: career?.rank.label,
        streak: career?.streak.days,
        trims: career?.trims.total,
      );
    }
    final projection = projectDeskPortfolio(
      portfolio: portfolio,
      pendingReceipt: receiptIsPending ? receipt : null,
      now: DateTime.now().toUtc(),
      assetName: (assetId) => _knownCompany(assetId)?.name,
      assetLogo: (assetId) => _knownCompany(assetId)?.logoUrl,
    );
    return DeskSnapshot(
      handle: profile.handle ?? '',
      paperValue: projection.paperValue,
      paperValueState: projection.valueState,
      wallStreetLine: WallStreetClock.label(DateTime.now(), context.l10n),
      rank: career?.rank.label,
      streak: career?.streak.days,
      trims: career?.trims.total,
      holdings: projection.holdings,
      mission: _coherentMissionBoard?.missions
          .where((m) => m.status != CareerMissionStatus.complete)
          .firstOrNull
          ?.title,
    );
  }

  MarketCompany? _knownCompany(String assetId) {
    MarketCompany? fallback;
    for (final company in [
      ?_latestCompany,
      ..._holdingCompanies.values,
      ...?_market?.companies,
      ...?_market?.starterCompanies,
      ...?_market?.recents.companies,
    ]) {
      if (company.assetId != assetId) continue;
      fallback ??= company;
      if (company.logoUrl?.isNotEmpty == true) return company;
    }
    return fallback;
  }

  /// A held token's trusted price per displayed share, or null when unknown.
  double? _holdingPrice(WalletStockBalance holding) =>
      _holdingUsd[holding.mint];

  /// Trusted per-share prices for held tokens (holding_prices.dart), read at
  /// most every 30 seconds. After failures, the last read serves up to ten
  /// minutes; then holdings show no value until a read succeeds.
  Future<void> _refreshHoldingPrices() async {
    final reader = _holdingPrices;
    if (reader == null || _readingHoldingPrices) return;
    final mints = {
      ...?realWalletHoldings(widget.account)?.stockTokens.map((h) => h.mint),
    };
    final key = (mints.toList()..sort()).join(',');
    final readAt = _holdingPricesReadAt;
    final age = readAt == null ? null : DateTime.now().difference(readAt);
    if (key == _holdingPricesKey &&
        age != null &&
        age < const Duration(seconds: 30)) {
      return;
    }
    if (mints.isEmpty) {
      _holdingPricesKey = key;
      if (_holdingUsd.isNotEmpty) setState(() => _holdingUsd = const {});
      return;
    }
    _readingHoldingPrices = true;
    try {
      final prices = await reader.read(mints);
      if (!mounted) return;
      setState(() {
        _holdingUsd = Map.unmodifiable(prices);
        _holdingPricesKey = key;
        _holdingPricesReadAt = DateTime.now();
      });
    } catch (_) {
      if (mounted &&
          _holdingUsd.isNotEmpty &&
          (age == null || age > const Duration(minutes: 10))) {
        setState(() => _holdingUsd = const {});
      }
    } finally {
      _readingHoldingPrices = false;
    }
  }

  Future<void> _resolveHoldingCompanies() async {
    final generation = _portfolioGeneration;
    final ids = <String>{
      ...?_portfolio?.positions.map((p) => p.assetId),
      ...?realWalletHoldings(widget.account)?.stockTokens.map((p) => p.assetId),
    };
    await Future.wait(
      ids.map((id) async {
        if (_knownCompany(id)?.logoUrl != null || !_resolvingHoldings.add(id)) {
          return;
        }
        try {
          final company = await _market?.findCompany(id);
          if (mounted &&
              generation == _portfolioGeneration &&
              company != null) {
            setState(() => _holdingCompanies[id] = company);
          }
        } catch (_) {
          // The next portfolio refresh retries metadata independently of values.
        } finally {
          _resolvingHoldings.remove(id);
        }
      }),
    );
  }

  Future<void> _openAssetId(String id, {String? variantMint}) async {
    // A second tap while the company is looked up does not open it twice.
    if (_assetOpening) return;
    _assetOpening = true;
    final generation = _portfolioGeneration;
    try {
      final company = _knownCompany(id) ?? await _market?.findCompany(id);
      if (!mounted || generation != _portfolioGeneration) return;
      if (company == null) {
        _message(context.l10n.appStockCouldNotOpen);
        return;
      }
      // A held token that discovery does not list still opens its company.
      final listed =
          variantMint != null &&
          company.asset.variants.any((v) => v.mint == variantMint);
      // The page is opening: from inside it, other companies may open.
      _assetOpening = false;
      await _openCompany(
        listed ? company.withVariant(variantMint) : company,
        variantMint: listed ? variantMint : null,
      );
    } catch (_) {
      if (mounted) _message(context.l10n.appStockCouldNotOpen);
    } finally {
      _assetOpening = false;
    }
  }

  void _openHistory({bool forceReal = false}) {
    if (_realMoney || forceReal) {
      final account = widget.account;
      final origin = PracticeAccountConfig.fromEnvironment().apiUri;
      if (!_signedIn || account == null) {
        unawaited(_openSignIn());
        return;
      }
      if (origin == null) {
        _message(context.l10n.appHistoryCouldNotConnect);
        return;
      }
      Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (pageContext) => LiveTradeHistoryScreen(
            account: account,
            origin: origin,
            onBack: () => Navigator.pop(pageContext),
            logoForAsset: (assetId, mint) => _knownCompany(assetId)?.logoUrl,
            nameForAsset: (assetId, mint) =>
                _liveCapabilities?.forMint(mint)?.name,
            shareScale: (mint, decimals) =>
                liveShareScale(account, mint, decimals),
            onOpenAsset: (assetId, mint) =>
                _openAssetId(assetId, variantMint: mint),
          ),
        ),
      );
      return;
    }
    Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (pageContext) => Scaffold(
          backgroundColor: Colors.white,
          appBar: AppBar(
            title: Text(pageContext.l10n.commonHistory),
            backgroundColor: Colors.white,
            surfaceTintColor: Colors.transparent,
          ),
          body: SingleChildScrollView(
            padding: const EdgeInsets.all(22),
            child: DeskActivity(
              orders: _portfolio?.recentOrders ?? const [],
              preview: false,
              onOpenAsset: (id) => unawaited(_openAssetId(id)),
            ),
          ),
        ),
      ),
    );
  }

  void _openCommunity({String scope = 'everyone'}) {
    final repository = _community;
    if (repository == null) {
      unawaited(_openSignIn());
      return;
    }
    Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => CommunityScreen(
          repository: repository,
          initialScope: scope,
          onOpenAsset: (id) => unawaited(_openAssetId(id)),
          onReport: widget.account?.relationshipsController == null
              ? null
              : (post) async {
                  final done = await widget.account!.relationshipsController!
                      .reportReason(
                        reasonId: post.id,
                        category: ReasonReportCategory.other,
                      );
                  if (mounted && !done) {
                    _message(context.l10n.appReportNotSent);
                  }
                },
          onBlock: widget.account?.relationshipsController == null
              ? null
              : (post) async {
                  final done = await widget.account!.relationshipsController!
                      .setBlocked(
                        socialId: post.socialId,
                        blocked: true,
                        knownHandle: post.handle,
                      );
                  if (mounted && !done) {
                    _message(context.l10n.appBlockFailed);
                  }
                },
        ),
      ),
    );
  }

  Future<void> _completeSignedInEntry() async {
    final generation = _portfolioGeneration;
    try {
      await widget.session.enterSignedInApp();
    } catch (_) {
      if (mounted && generation == _portfolioGeneration) {
        setState(() => _accountEntryFailed = true);
      }
    } finally {
      if (mounted && generation == _portfolioGeneration) {
        setState(() => _accountEntryRunning = false);
      }
    }
  }

  Future<void> _openSignIn({bool expiredGuestRecovery = false}) async {
    _skipIntroAfterAuth = widget.session.launchStep == ProductLaunchStep.app;
    var finished = false;
    void close() {
      if (finished || !mounted) return;
      finished = true;
      final navigator = Navigator.maybeOf(context);
      if (navigator?.canPop() == true) navigator!.pop();
    }

    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => ProductSignInScreen(
          controller: widget.account,
          configurationFailed: widget.accountConfigurationFailed,
          expiredGuestRecovery: expiredGuestRecovery,
          onLater: close,
          onSignedIn: close,
        ),
      ),
    );
  }

  Future<void> _openPersona() async {
    if (!mounted) return;
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) =>
            PersonaPickerPage(onChoose: widget.session.choosePersona),
      ),
    );
  }

  Future<void> _openSettings() async {
    // A second tap while Settings opens does not open it twice.
    if (_settingsOpen || !mounted || widget.session.profile == null) return;
    final portfolio = widget.account?.portfolioRepository;
    // Settings opens at once; its wallet rows fill in when this refresh
    // lands (the account forwards portfolio changes to the screen), and stay
    // explicitly unavailable if it fails.
    if (_signedIn && portfolio != null) {
      unawaited(portfolio.refresh().catchError((Object _) {}));
    }
    _settingsOpen = true;
    try {
      await _pushSettings();
    } finally {
      _settingsOpen = false;
    }
  }

  Future<void> _pushSettings() async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => ListenableBuilder(
          listenable: Listenable.merge([
            ReviewFeedback.shared,
            _usageSharing,
            ?_tradePush,
            widget.session,
            if (widget.account != null) widget.account!,
          ]),
          builder: (context, _) => ProductSettingsScreen(
            onNotificationChanged: (kind, value) async {
              if (kind != SettingsNotificationKind.tradesAndReceipts) return;
              await _tradePush?.setEnabled(value);
              final error = _tradePush?.error;
              if (mounted) {
                UsageScope.of(this.context).track(
                  events.ProductEvent.pushOptIn(
                    enabled: value && error == null,
                    permission: !value
                        ? events.PermissionOutcome.notAsked
                        : error == null
                        ? events.PermissionOutcome.granted
                        : events.PermissionOutcome.denied,
                  ),
                );
              }
              if (mounted && error != null) {
                _message(error.message(this.context.l10n));
              }
            },
            onSoundChanged: (value) =>
                unawaited(ReviewFeedback.shared.setSound(value)),
            usageEnabled: _usageSharing.value ?? false,
            onUsageChanged: UsageScope.of(this.context).recorder == null
                ? null
                : (value) {
                    _usageSharing.value = value;
                    unawaited(
                      UsageScope.of(this.context).recorder!.setEnabled(value),
                    );
                  },
            onHapticsChanged: (value) =>
                unawaited(ReviewFeedback.shared.setHaptics(value)),
            onChangePersona: _openPersona,
            onMoney: () => unawaited(_openFunding()),
            onReminderPreferences: () {
              final principal = _paperPrincipalKey ?? 'local';
              Navigator.of(context).push<void>(
                MaterialPageRoute(
                  builder: (pageContext) => ReminderPreferencePage(
                    preferences: widget.preferences,
                    principal: principal,
                    syncPreferences: widget.account?.syncReminderPreferences,
                    setReminder: (preference) =>
                        ProductNotificationPermission.setReminder(
                          preference,
                          journey: _dailyDesk?.journey,
                        ),
                    onDone: () async {
                      _syncReminder();
                      if (pageContext.mounted) Navigator.pop(pageContext);
                    },
                  ),
                ),
              );
            },
            onHelp: () => _openInformation(ProductInformation.contact),
            onTerms: () => _openInformation(ProductInformation.terms),
            onPrivacy: () => _openInformation(ProductInformation.privacy),
            state: _settingsState(context.l10n, context.formats),
            reasonPrivacy: _reasonPrivacy.bound ? _reasonPrivacy : null,
            onSignIn: _openSignIn,
            onSignOut: _signedIn
                ? () => unawaited(_signOutFromSettings())
                : null,
            onWalletCopy: (address) => unawaited(
              Clipboard.setData(ClipboardData(text: address)).then((_) {
                if (mounted) _message(this.context.l10n.appWalletAddressCopied);
              }),
            ),
            onWalletExport: _walletRecoveryUri == null
                ? null
                : () => unawaited(_openWalletRecovery()),
            onCloseAccount: widget.account?.canCloseAccount == true
                ? () => unawaited(_confirmCloseAccount())
                : null,
            onResetPaper:
                _paperReset != null &&
                    _portfolio != null &&
                    (_paperReset?.state.failure !=
                            PaperResetFailure.protectedStorage ||
                        _paperReset?.state.hasPendingMutation == true)
                ? _resetPaperFromSettings
                : null,
          ),
        ),
      ),
    );
  }

  void _openInformation(ProductInformation information) {
    Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => ProductInformationScreen(information: information),
      ),
    );
  }

  ProductSettingsState _settingsState(
    AppLocalizations l10n,
    AppFormats formats,
  ) {
    final profile = widget.session.profile!;
    final paperLimit = int.tryParse(_career.summary?.rank.paperLimit ?? '');
    final wallet =
        widget.account?.portfolioState?.context?.embeddedSolanaWallet;
    final walletAddress = wallet?.isCandidate == true ? wallet!.address : null;
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    return ProductSettingsState(
      account: SettingsAccountState(
        signedIn: _signedIn,
        handle: profile.handle == null ? '' : '@${profile.handle}',
        persona: profile.persona?.label(l10n) ?? '',
      ),
      notifications: {
        if (_tradePush?.available == true || _tradePush?.enabled == true)
          SettingsNotificationKind.tradesAndReceipts: SettingsNotificationValue(
            enabled: _tradePush!.enabled,
            updating: _tradePush!.busy,
          ),
      },
      quietHours: SettingsQuietHours(
        enabled: false,
        startLabel: formats.time12(DateTime(2000, 1, 1, 22)),
        endLabel: formats.time12(DateTime(2000, 1, 1, 7)),
        available: false,
      ),
      appearance: SettingsAppearanceState(
        soundEnabled: ReviewFeedback.shared.sound,
        hapticsEnabled: ReviewFeedback.shared.haptics,
        animationsEnabled: !reduceMotion,
        systemReduceMotionEnabled: reduceMotion,
      ),
      paper: SettingsPaperState(
        limit: paperLimit ?? 10000,
        resetAvailable:
            _paperReset != null &&
            _portfolio != null &&
            (_paperReset?.state.failure != PaperResetFailure.protectedStorage ||
                _paperReset?.state.hasPendingMutation == true),
        resetPending: _paperReset?.state.hasPendingMutation == true,
      ),
      money: SettingsMoneyState(
        availability: _signedIn
            ? SettingsFeatureAvailability.available
            : SettingsFeatureAvailability.unavailable,
      ),
      wallet: SettingsWalletState(
        availability: walletAddress == null
            ? SettingsFeatureAvailability.unavailable
            : SettingsFeatureAvailability.available,
        address: walletAddress,
      ),
    );
  }

  Future<void> _signOutFromSettings() async {
    _guestAccessApproved = false;
    _entryAccountGateOpen = true;
    _skipIntroAfterAuth = false;
    await widget.preferences.remove(guestChoiceKey);
    await ProductNotificationPermission.setReminder('off');
    await _tradePush?.beforeSignOut();
    await widget.account?.signOut();
    if (!mounted) return;
    final navigator = Navigator.maybeOf(context);
    if (navigator?.canPop() == true) navigator!.pop();
  }

  Future<void> _confirmCloseAccount() async {
    final close = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(dialogContext.l10n.appCloseAccountTitle),
        content: Text(
          widget
                      .account
                      ?.portfolioState
                      ?.context
                      ?.embeddedSolanaWallet
                      .isCandidate !=
                  true
              ? dialogContext.l10n.appCloseAccountBodyNoWallet
              : dialogContext.l10n.appCloseAccountBodyWallet,
        ),
        actions: [
          if (_walletRecoveryUri != null)
            TextButton(
              onPressed: () {
                Navigator.pop(dialogContext, false);
                unawaited(_openWalletRecovery());
              },
              child: Text(dialogContext.l10n.appCloseAccountBackUpWallet),
            ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(dialogContext.l10n.commonCancel),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: ProductColor.loss),
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(dialogContext.l10n.appCloseAccountConfirm),
          ),
        ],
      ),
    );
    final account = widget.account;
    if (close != true || account == null || !mounted) return;
    // Closing can take a few seconds; nothing else can be tapped meanwhile.
    final busy = DialogRoute<void>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => PopScope(
        canPop: false,
        child: AlertDialog(
          content: Row(
            children: [
              const SizedBox.square(
                dimension: 22,
                child: CircularProgressIndicator(strokeWidth: 2.5),
              ),
              const SizedBox(width: 18),
              Expanded(child: Text(dialogContext.l10n.appCloseAccountClosing)),
            ],
          ),
        ),
      ),
    );
    final navigator = Navigator.of(context);
    unawaited(navigator.push(busy));
    await account.closeAccount();
    if (busy.isActive) navigator.removeRoute(busy);
    if (!mounted) return;
    // A failed closure leaves the player signed in with an open account:
    // stay in Settings and say so, instead of closing it as if it worked.
    if (account.errorCode?.startsWith('PRACTICE_ACCOUNT_CLOSURE') == true) {
      _message(context.l10n.appCloseAccountFailed);
      return;
    }
    final settings = Navigator.maybeOf(context);
    if (settings?.canPop() == true) settings!.pop();
  }

  Uri? get _walletRecoveryUri {
    if (!_signedIn) return null;
    final wallet =
        widget.account?.portfolioState?.context?.embeddedSolanaWallet;
    if (wallet?.isCandidate != true || wallet?.address == null) return null;
    return walletRecoveryLink(
      const String.fromEnvironment('TRIMMY_WALLET_RECOVERY_URL'),
      wallet!.address!,
    );
  }

  Future<void> _openWalletRecovery() async {
    final uri = _walletRecoveryUri;
    if (uri == null) return;
    final generation = _portfolioGeneration;
    try {
      if (await launchUrl(uri, mode: LaunchMode.externalApplication)) return;
    } catch (_) {
      // Never log the browser session or credentials. The page authenticates
      // independently; only the expected public address leaves this app.
    }
    if (mounted && generation == _portfolioGeneration) {
      _message(context.l10n.appWalletBackupFailed);
    }
  }

  void _message(String text) {
    showProductNotice(context, text);
  }
}

class _FirstTradePrompt extends StatelessWidget {
  const _FirstTradePrompt({
    required this.ready,
    required this.message,
    required this.onRetry,
  });

  final bool ready;
  final String message;
  final Future<void> Function() onRetry;

  @override
  Widget build(BuildContext context) => ProductCard(
    color: ProductColor.paperRaised,
    radius: 26,
    padding: const EdgeInsets.fromLTRB(12, 12, 16, 12),
    child: Row(
      children: [
        const ProductMotionIcon(
          file: 'goal-chart-animated.png',
          animatedFile: 'goal-chart-animated.gif',
          size: 48,
        ),
        const SizedBox(width: 13),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                ready ? context.l10n.appFirstTradePrompt : message,
                style: const TextStyle(
                  fontWeight: FontWeight.w800,
                  height: 1.3,
                ),
              ),
              if (!ready) ...[
                const SizedBox(height: 5),
                TextButton(
                  key: const ValueKey('first-trade-paper-retry'),
                  onPressed: onRetry,
                  child: Text(context.l10n.commonTryAgain),
                ),
              ],
            ],
          ),
        ),
      ],
    ),
  );
}

class _ProductProfileUnavailable extends StatelessWidget {
  const _ProductProfileUnavailable({
    required this.message,
    required this.loading,
    required this.onRetry,
  });

  /// Shown once loading has failed. Null while loading.
  final String? message;
  final bool loading;
  final Future<void> Function() onRetry;

  @override
  Widget build(BuildContext context) => ProductStatePage(
    artwork: TrimmyLiquidMark(size: 112, animate: loading),
    title: loading
        ? context.l10n.appOpeningTrimmy
        : context.l10n.appCouldNotOpenTrimmy,
    message: loading ? null : message,
    actions: [
      if (!loading)
        ProductButton(label: context.l10n.commonTryAgain, onPressed: onRetry),
    ],
  );
}

class _PaperDeskUnavailable extends StatelessWidget {
  const _PaperDeskUnavailable({
    required this.message,
    required this.loading,
    required this.onRetry,
  });
  final String message;
  final bool loading;
  final Future<void> Function() onRetry;

  @override
  Widget build(BuildContext context) => ProductStatePage(
    artwork: loading
        ? const TrimmyLiquidMark(size: 112)
        : const ProductMotionIcon(
            file: 'nav-plumpy-desk.png',
            animatedFile: 'nav-plumpy-desk.gif',
            size: 96,
          ),
    title: loading
        ? context.l10n.appOpeningDesk
        : context.l10n.appCouldNotOpenDesk,
    message: loading ? null : message,
    actions: [
      if (!loading)
        ProductButton(label: context.l10n.commonTryAgain, onPressed: onRetry),
    ],
  );
}

class _CareerUnavailable extends StatelessWidget {
  const _CareerUnavailable({required this.loading, required this.onRetry});
  final bool loading;
  final Future<void> Function() onRetry;

  @override
  Widget build(BuildContext context) => ProductStatePage(
    artwork: loading
        ? const TrimmyLiquidMark(size: 112)
        : const ProductMotionIcon(
            file: 'goal-chart-animated.png',
            animatedFile: 'goal-chart-animated.gif',
            size: 96,
          ),
    title: loading
        ? context.l10n.appOpeningTrade
        : context.l10n.appCouldNotLoadTrade,
    message: loading ? null : context.l10n.appCouldNotLoadTradeBody,
    actions: [
      if (!loading)
        ProductButton(label: context.l10n.commonTryAgain, onPressed: onRetry),
    ],
  );
}

final class _UnavailablePaperOrderRepository implements PaperOrderRepository {
  const _UnavailablePaperOrderRepository();

  @override
  Future<PaperOrderQuote> quote(PaperOrderIntent intent) =>
      Future.error(const PaperOrderException(PaperOrderFailure.unavailable));

  @override
  Future<PaperReasonReceipt> saveReason(PaperOrderReason reason) =>
      Future.error(const CareerException(CareerFailure.unavailable));

  @override
  Future<PaperOrderReceipt> submit(PaperOrderSubmission submission) =>
      Future.error(const PaperOrderException(PaperOrderFailure.unavailable));
}

bool _positive(String value) =>
    (_paperMicros(value) ?? BigInt.zero) > BigInt.zero;

BigInt? _paperMicros(String raw) {
  final value = raw.replaceAll(',', '');
  if (!RegExp(r'^(?:0|[1-9][0-9]*)(?:\.[0-9]{1,6})?$').hasMatch(value)) {
    return null;
  }
  final parts = value.split('.');
  final fraction = (parts.length == 2 ? parts[1] : '').padRight(6, '0');
  return BigInt.parse(parts.first) * BigInt.from(1000000) +
      BigInt.parse(fraction.isEmpty ? '0' : fraction);
}
