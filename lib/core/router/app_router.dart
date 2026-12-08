import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../features/capture/presentation/camera_screen.dart';
import '../../features/editor/presentation/editor_screen.dart';
import '../../features/library/presentation/home_screen.dart';
import '../../features/reader/presentation/reader_screen.dart';
import '../../features/settings/presentation/logging_screen.dart';
import '../../features/settings/presentation/settings_screen.dart';

final appRouterProvider = Provider<GoRouter>((ref) {
  return GoRouter(
    initialLocation: '/home',
    routes: [
      GoRoute(
        path: '/home',
        builder: (context, state) => const HomeScreen(),
      ),
      GoRoute(
        path: '/camera',
        builder: (context, state) => CameraScreen(
          existingScanId: state.uri.queryParameters['scanId'],
        ),
      ),
      GoRoute(
        path: '/editor/:scanId',
        builder: (context, state) {
          final pageParam = state.uri.queryParameters['page'];
          return EditorScreen(
            scanId: state.pathParameters['scanId']!,
            initialPage: int.tryParse(pageParam ?? '') ?? 0,
          );
        },
      ),
      GoRoute(
        path: '/reader/:scanId',
        builder: (context, state) => ReaderScreen(
          scanId: state.pathParameters['scanId']!,
        ),
      ),
      GoRoute(
        path: '/settings',
        builder: (context, state) => const SettingsScreen(),
      ),
      GoRoute(
        path: '/settings/logging',
        builder: (context, state) => const LoggingScreen(),
      ),
    ],
  );
});
