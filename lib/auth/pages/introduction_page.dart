import '/auth/pages/host_page.dart';
import '/auth/pages/login.dart';
import '/shared/widgets/startroom_dialog.dart';

import 'package:material_ui/material_ui.dart';
import 'package:matrix/matrix.dart';
import 'package:provider/provider.dart';
import 'package:go_router/go_router.dart';
import 'package:easy_localization/easy_localization.dart';

/// The first-run onboarding page shown at `/intro`, right after the age gate.
///
/// Walks the user through:
/// 1. Welcome
/// 2. A short "how to use this app" tour (feed, posting, rooms/feeds, privacy)
/// 3. Account explainer
/// 4. Homeserver selection ([HostPage])
/// 5. Login ([LoginPage])
/// 6. A "you're in" page that completes onboarding
///
/// The tour is skippable, and pages stay gated: the login page needs a
/// homeserver, the final page needs a logged-in client.
///
/// If a `?goto=` deep-link destination was preserved by the route guard,
/// the final "Continue to App" button honors it (after validating it via
/// [safeGotoDestination] in the calling route).
class IntroductionPage extends StatefulWidget {
  /// Optional destination to navigate to once the user completes the
  /// introduction / login flow. Set from the `?goto=` query parameter on
  /// the `/intro` route (see [safeGotoDestination] in
  /// `lib/shared/utils/routing_utils.dart`).
  final String? goto;

  const IntroductionPage({super.key, this.goto});

  @override
  State<IntroductionPage> createState() => _IntroductionState();
}

/// One screen of the onboarding wizard.
class _Step {
  const _Step({
    required this.id,
    required this.titleKey,
    this.icon,
    this.descKey,
    this.tipKeys = const <String>[],
  });

  final String id;
  final String titleKey;

  /// Set for the "how to use this app" tour pages, which render a large icon.
  final IconData? icon;
  final String? descKey;

  /// Bullet points shown under the description of a tour page.
  final List<String> tipKeys;

  bool get isTourPage => icon != null;
}

const List<_Step> _steps = [
  _Step(
    id: 'welcome',
    titleKey: 'intro.welcome.title',
    descKey: 'intro.welcome.desc',
  ),
  _Step(
    id: 'tourFeed',
    titleKey: 'intro.tour.feed.title',
    icon: Icons.dynamic_feed_rounded,
    descKey: 'intro.tour.feed.desc',
    tipKeys: <String>[
      'intro.tour.feed.tip1',
      'intro.tour.feed.tip2',
      'intro.tour.feed.tip3',
    ],
  ),
  _Step(
    id: 'tourCreate',
    titleKey: 'intro.tour.create.title',
    icon: Icons.edit_note_rounded,
    descKey: 'intro.tour.create.desc',
    tipKeys: <String>[
      'intro.tour.create.tip1',
      'intro.tour.create.tip2',
      'intro.tour.create.tip3',
    ],
  ),
  _Step(
    id: 'tourRooms',
    titleKey: 'intro.tour.rooms.title',
    icon: Icons.rss_feed_rounded,
    descKey: 'intro.tour.rooms.desc',
    tipKeys: <String>[
      'intro.tour.rooms.tip1',
      'intro.tour.rooms.tip2',
      'intro.tour.rooms.tip3',
    ],
  ),
  _Step(
    id: 'tourPrivacy',
    titleKey: 'intro.tour.privacy.title',
    icon: Icons.shield_rounded,
    descKey: 'intro.tour.privacy.desc',
    tipKeys: <String>[
      'intro.tour.privacy.tip1',
      'intro.tour.privacy.tip2',
      'intro.tour.privacy.tip3',
    ],
  ),
  _Step(
    id: 'account',
    titleKey: 'intro.account.title',
    icon: Icons.person_add_alt_1_rounded,
    descKey: 'intro.account.desc',
  ),
  _Step(id: 'host', titleKey: 'intro.host.title'),
  _Step(id: 'login', titleKey: 'intro.login.title'),
  _Step(id: 'finished', titleKey: 'intro.finished.title'),
];

const int _tourEndIndex = 5; // index of the first non-tour page

class _IntroductionState extends State<IntroductionPage> {
  late final Client client = Provider.of<Client>(context, listen: false);
  final PageController _controller = PageController();
  int _currentPage = 0;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  /// A homeserver has to be picked before the login screen makes sense.
  ///
  /// Guarded because test doubles may not stub the getter at all.
  bool get _hasHomeserver {
    try {
      return client.homeserver.toString().isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  bool _canEnter(int index) {
    if (index < 0 || index >= _steps.length) return false;
    return switch (_steps[index].id) {
      'login' => _hasHomeserver,
      'finished' => client.isLogged(),
      _ => true,
    };
  }

  /// Blocked forward navigation gets an explanation instead of a dead button.
  String? get _blockedHintKey {
    if (_steps[_currentPage].id == 'host' && !_hasHomeserver) {
      return 'intro.tour.hint.host_first';
    }
    if (_steps[_currentPage].id == 'login' && !client.isLogged()) {
      return 'intro.tour.hint.login_first';
    }
    return null;
  }

  void _goTo(int index, {bool force = false}) {
    if (index == _currentPage) return;
    if (!force && index > _currentPage && !_canEnter(index)) {
      final hint = _blockedHintKey;
      if (hint != null) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(hint.tr())));
      }
      return;
    }
    if (index < 0 || index >= _steps.length) return;
    setState(() => _currentPage = index);
    _controller.animateToPage(
      index,
      duration: const Duration(milliseconds: 250),
      curve: Curves.easeOut,
    );
  }

  void _next({bool force = false}) => _goTo(_currentPage + 1, force: force);

  void _back() => _goTo(_currentPage - 1);

  /// Jump straight from the tour to the account/homeserver steps.
  void _skipTour() => _goTo(_tourEndIndex);

  Widget _tourBullets(List<String> tipKeys) {
    final tips = tipKeys.map((key) => key.tr()).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final tip in tips)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  Icons.check_circle_outline_rounded,
                  size: 18,
                  color: Theme.of(context).colorScheme.primary,
                ),
                const SizedBox(width: 10),
                Expanded(child: Text(tip)),
              ],
            ),
          ),
      ],
    );
  }

  Widget _loggedInBadge() {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      children: [
        const SizedBox(height: 24),
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: scheme.primaryContainer.withValues(alpha: 0.4),
          ),
          child: Icon(
            Icons.check_circle_rounded,
            size: 56,
            color: scheme.primary,
          ),
        ),
        const SizedBox(height: 20),
        const Text('intro.isLoggedIn').tr(),
      ],
    );
  }

  Widget _page(_Step step) {
    final theme = Theme.of(context);

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(24, 16, 24, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (step.id == 'welcome')
            Padding(
              padding: const EdgeInsets.only(bottom: 24),
              child: Image(
                image: const AssetImage('assets/icon/logo.png'),
                errorBuilder:
                    (ctx, err, stack) =>
                        const Icon(Icons.image_not_supported, size: 80),
              ),
            )
          else if (step.icon != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 20),
              child: Container(
                padding: const EdgeInsets.all(18),
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: theme.colorScheme.primaryContainer.withValues(
                    alpha: 0.4,
                  ),
                ),
                child: Icon(
                  step.icon,
                  size: 48,
                  color: theme.colorScheme.primary,
                ),
              ),
            ),
          Text(
            step.titleKey.tr(),
            textAlign: TextAlign.center,
            style: theme.textTheme.headlineSmall?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          if (step.descKey != null) ...[
            const SizedBox(height: 16),
            Text(
              step.descKey!.tr(),
              textAlign: step.isTourPage ? TextAlign.left : TextAlign.center,
              style: theme.textTheme.bodyLarge,
            ),
          ],
          if (step.tipKeys.isNotEmpty) ...[
            const SizedBox(height: 20),
            _tourBullets(step.tipKeys),
          ],
          if (step.id == 'account') const SizedBox(height: 20),
          if (step.id == 'host')
            client.isLogged()
                ? _loggedInBadge()
                : HostPage(onComplete: () => _next(force: true)),
          if (step.id == 'login')
            client.isLogged()
                ? _loggedInBadge()
                : LoginPage(
                    onComplete: () {
                      setState(() {});
                      // The user just authenticated; move on even if the
                      // client has not flipped to logged-in yet.
                      _next(force: true);
                    },
                  ),
          if (step.id == 'finished') _finishedPage(),
        ],
      ),
    );
  }

  Widget _finishedPage() {
    if (!client.isLogged()) {
      return Padding(
        padding: const EdgeInsets.only(top: 24),
        child: Text(
          'intro.isNotLoggedIn'.tr(),
          textAlign: TextAlign.center,
          style: Theme.of(context).textTheme.bodyLarge,
        ),
      );
    }

    return Column(
      children: [
        const SizedBox(height: 20),
        const Text('intro.finished.desc').tr(),
        const SizedBox(height: 20),
        SizedBox(
          width: double.infinity,
          child: FilledButton.icon(
            key: const Key('introGoButton'),
            onPressed: () async {
              final goRouter = GoRouter.of(context);
              await showStartroomDialog(context, client);
              if (mounted) {
                // Honor the `?goto=` deep-link destination if one was passed
                // (e.g. from a deep link to a room feed). Falls back to `/`
                // for the normal manual flow.
                final destination = widget.goto ?? '/';
                goRouter.go(destination);
              }
            },
            icon: const Icon(Icons.arrow_forward_rounded),
            label: const Text('intro.finished.buttons.go').tr(),
          ),
        ),
      ],
    );
  }

  Widget _progressDots() {
    final scheme = Theme.of(context).colorScheme;
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        for (int i = 0; i < _steps.length; i++)
          AnimatedContainer(
            duration: const Duration(milliseconds: 200),
            margin: const EdgeInsets.symmetric(horizontal: 3),
            height: 8,
            width: i == _currentPage ? 22 : 8,
            decoration: BoxDecoration(
              color:
                  i == _currentPage
                      ? scheme.primary
                      : scheme.primary.withValues(alpha: 0.25),
              borderRadius: BorderRadius.circular(4),
            ),
          ),
      ],
    );
  }

  Widget _footer() {
    final isLastPage = _currentPage == _steps.length - 1;
    final showTourActions = _currentPage < _tourEndIndex;

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 20),
      // Wrap keeps long (or untranslated) button labels from overflowing on
      // narrow screens: back on the left, skip in the middle, next right.
      child: Wrap(
        spacing: 8,
        runSpacing: 4,
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          if (_currentPage > 0)
            TextButton.icon(
              key: const Key('introBackButton'),
              onPressed: _back,
              icon: const Icon(Icons.arrow_back_rounded, size: 18),
              label: Text('intro.buttons.back'.tr()),
            ),
          if (showTourActions)
            TextButton(
              key: const Key('introSkipButton'),
              onPressed: _skipTour,
              child: Text('intro.buttons.skip'.tr()),
            ),
          if (!isLastPage)
            FilledButton.icon(
              key: const Key('introNextButton'),
              onPressed: _next,
              label: Text('intro.buttons.next'.tr()),
              icon: const Icon(Icons.arrow_forward_rounded, size: 18),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      key: const Key('onboardingWizard'),
      body: SafeArea(
        child: Column(
          children: [
            const SizedBox(height: 20),
            _progressDots(),
            const SizedBox(height: 12),
            Expanded(
              child: PageView.builder(
                controller: _controller,
                itemCount: _steps.length,
                onPageChanged: (index) {
                  // Swiping must respect the same gating as the Next button;
                  // snap back to the current step when it does not.
                  if (index > _currentPage && !_canEnter(index)) {
                    _controller.animateToPage(
                      _currentPage,
                      duration: const Duration(milliseconds: 200),
                      curve: Curves.easeOut,
                    );
                    return;
                  }
                  setState(() => _currentPage = index);
                },
                itemBuilder: (context, index) => _page(_steps[index]),
              ),
            ),
            _footer(),
          ],
        ),
      ),
    );
  }
}
