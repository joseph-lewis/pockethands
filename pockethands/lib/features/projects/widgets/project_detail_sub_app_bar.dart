import 'package:flutter/material.dart';

/// Slim secondary toolbar for ProjectDetailScreen (PRD §7.F8).
///
/// Mirrors the pattern of `_ChatSubAppBar` in `chat_screen.dart`.
/// Displays the full project name unclipped, with space for Install/Open
/// buttons, settings, and a background-job indicator (added in F8b–F8c).
///
/// Mounted as the `bottom:` slot of the AppBar in project_detail_screen.dart (F8d).
class ProjectDetailSubAppBar extends StatelessWidget
    implements PreferredSizeWidget {
  const ProjectDetailSubAppBar({
    super.key,
    required this.fullName,
  });

  /// The `owner/repo` full name of the project.
  final String fullName;

  @override
  Size get preferredSize => const Size.fromHeight(44);

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.surface,
      elevation: 1,
      child: SafeArea(
        top: false,
        bottom: false,
        child: SizedBox(
          height: preferredSize.height,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
            child: Row(
              children: [
                Flexible(
                  child: Text(
                    fullName,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                          color: scheme.onSurface,
                        ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
