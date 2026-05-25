// Riverpod state notifiers for the community MCP screens.
// Subsequent iterations wire these into the screen widgets and add
// optimistic-update logic; for now this file establishes the
// notifier shapes so other code can import the providers without
// a future rename churn.

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/server/server_config.dart';
import 'mcp_community_service.dart';
import 'models/community_submission.dart';

// ─── My Submissions list ──────────────────────────────────────────────

@immutable
class MySubmissionsState {
  const MySubmissionsState({
    this.isLoading = false,
    this.submissions = const <CommunitySubmission>[],
    this.unauthorized = false,
    this.forbidden = false,
    this.lastError,
  });

  final bool isLoading;
  final List<CommunitySubmission> submissions;
  final bool unauthorized;
  final bool forbidden;
  final String? lastError;

  MySubmissionsState copyWith({
    bool? isLoading,
    List<CommunitySubmission>? submissions,
    bool? unauthorized,
    bool? forbidden,
    String? lastError,
    bool clearLastError = false,
  }) {
    return MySubmissionsState(
      isLoading: isLoading ?? this.isLoading,
      submissions: submissions ?? this.submissions,
      unauthorized: unauthorized ?? this.unauthorized,
      forbidden: forbidden ?? this.forbidden,
      lastError: clearLastError ? null : (lastError ?? this.lastError),
    );
  }
}

class MySubmissionsController extends StateNotifier<MySubmissionsState> {
  MySubmissionsController({required Ref ref})
      : _ref = ref,
        super(const MySubmissionsState());

  final Ref _ref;

  Future<void> refresh() async {
    state = state.copyWith(isLoading: true, clearLastError: true);
    final service = _ref.read(mcpCommunityServiceProvider);
    final baseUrl = _ref.read(serverConfigProvider).baseUrl;
    final result = await service.listMine(baseUrl: baseUrl);
    if (!mounted) return;
    switch (result) {
      case ListSubmissionsOk(:final submissions):
        state = state.copyWith(
          isLoading: false,
          submissions: submissions,
          unauthorized: false,
          forbidden: false,
        );
      case ListSubmissionsUnauthorized():
        state = state.copyWith(isLoading: false, unauthorized: true);
      case ListSubmissionsForbidden():
        state = state.copyWith(isLoading: false, forbidden: true);
      case ListSubmissionsError(:final message):
        state = state.copyWith(isLoading: false, lastError: message);
    }
  }
}

final mySubmissionsControllerProvider = StateNotifierProvider.autoDispose<
    MySubmissionsController, MySubmissionsState>((ref) {
  final c = MySubmissionsController(ref: ref);
  // ignore: discarded_futures
  c.refresh();
  return c;
});

// ─── Admin list ───────────────────────────────────────────────────────

@immutable
class AdminSubmissionsState {
  const AdminSubmissionsState({
    this.isLoading = false,
    this.submissions = const <CommunitySubmission>[],
    this.statusFilter = 'pending',
    this.unauthorized = false,
    this.forbidden = false,
    this.lastError,
  });

  final bool isLoading;
  final List<CommunitySubmission> submissions;

  /// One of 'pending' | 'approved' | 'rejected' | 'withdrawn' | 'all'.
  final String statusFilter;

  final bool unauthorized;
  final bool forbidden;
  final String? lastError;

  AdminSubmissionsState copyWith({
    bool? isLoading,
    List<CommunitySubmission>? submissions,
    String? statusFilter,
    bool? unauthorized,
    bool? forbidden,
    String? lastError,
    bool clearLastError = false,
  }) {
    return AdminSubmissionsState(
      isLoading: isLoading ?? this.isLoading,
      submissions: submissions ?? this.submissions,
      statusFilter: statusFilter ?? this.statusFilter,
      unauthorized: unauthorized ?? this.unauthorized,
      forbidden: forbidden ?? this.forbidden,
      lastError: clearLastError ? null : (lastError ?? this.lastError),
    );
  }
}

class AdminSubmissionsController
    extends StateNotifier<AdminSubmissionsState> {
  AdminSubmissionsController({required Ref ref})
      : _ref = ref,
        super(const AdminSubmissionsState());

  final Ref _ref;

  Future<void> refresh() async {
    state = state.copyWith(isLoading: true, clearLastError: true);
    final service = _ref.read(mcpCommunityServiceProvider);
    final baseUrl = _ref.read(serverConfigProvider).baseUrl;
    final filter = state.statusFilter == 'all' ? null : state.statusFilter;
    final result = await service.listAdmin(
      baseUrl: baseUrl,
      statusFilter: filter,
    );
    if (!mounted) return;
    switch (result) {
      case ListSubmissionsOk(:final submissions):
        state = state.copyWith(
          isLoading: false,
          submissions: submissions,
          unauthorized: false,
          forbidden: false,
        );
      case ListSubmissionsUnauthorized():
        state = state.copyWith(isLoading: false, unauthorized: true);
      case ListSubmissionsForbidden():
        state = state.copyWith(isLoading: false, forbidden: true);
      case ListSubmissionsError(:final message):
        state = state.copyWith(isLoading: false, lastError: message);
    }
  }

  Future<void> setFilter(String filter) async {
    state = state.copyWith(statusFilter: filter);
    await refresh();
  }
}

final adminSubmissionsControllerProvider = StateNotifierProvider.autoDispose<
    AdminSubmissionsController, AdminSubmissionsState>((ref) {
  return AdminSubmissionsController(ref: ref);
});

/// Cached for the session — `true` when the signed-in user is in the
/// server's admin allowlist. Discovered by probing the admin list
/// endpoint on demand (see PRD §2.6).
final isAdminProbeProvider = FutureProvider<bool>((ref) async {
  final service = ref.watch(mcpCommunityServiceProvider);
  final baseUrl = ref.watch(serverConfigProvider).baseUrl;
  final result = await service.listAdmin(baseUrl: baseUrl);
  return result is ListSubmissionsOk;
});
