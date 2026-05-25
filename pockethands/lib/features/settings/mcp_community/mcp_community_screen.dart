// Top-level tabbed shell for the Community MCP catalog feature.
// Defaults to "My Submissions"; the "Admin Review" tab only shows
// when the session-cached admin probe (PRD §2.6) returns true.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'mcp_community_state.dart';
import 'screens/admin_review_screen.dart';
import 'screens/my_submissions_screen.dart';
import 'screens/submit_new_screen.dart';

class McpCommunityScreen extends ConsumerWidget {
  const McpCommunityScreen({super.key});

  static const String routePath = '/settings/mcp-community';
  static const String routeName = 'mcp-community';

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isAdminAsync = ref.watch(isAdminProbeProvider);
    final isAdmin = isAdminAsync.maybeWhen(
      data: (v) => v,
      orElse: () => false,
    );

    final tabs = <Tab>[
      const Tab(text: 'My Submissions'),
      const Tab(text: 'Submit New'),
      if (isAdmin) const Tab(text: 'Admin Review'),
    ];
    final views = <Widget>[
      const MySubmissionsScreen(),
      const SubmitNewScreen(),
      if (isAdmin) const AdminReviewScreen(),
    ];

    return DefaultTabController(
      length: tabs.length,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Community MCPs'),
          bottom: TabBar(tabs: tabs),
        ),
        body: TabBarView(children: views),
      ),
    );
  }
}
