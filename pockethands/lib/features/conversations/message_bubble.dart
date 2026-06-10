// MessageBubble — renders a single `kind=message` event as a chat
// bubble with Markdown body (PRD §6.1, §7.4, tracker line "Markdown
// rendering, code blocks, basic message UI").
//
// What this iter ships:
//   - Bubble container (user right-aligned with primary tint;
//     assistant / system left-aligned with neutral surface) — same
//     visuals as the previous plain-text iteration, just with the
//     `Text` replaced by `MarkdownBody`.
//   - Markdown body via `flutter_markdown` so assistant responses
//     get headings, lists, bold/italic, blockquotes, links, and
//     inline `code`.
//   - Fenced code blocks rendered in a monospace block with a
//     subtle surface fill so multi-line snippets don't blow out
//     the bubble. No syntax highlighting in this iter — PRD §6.1
//     calls for `flutter_highlight`, but the tracker line scopes
//     this task to "code blocks, basic message UI" and adding a
//     second library + theme is out of scope. A follow-up iter
//     can layer syntax colours via `MarkdownStyleSheet.codeblock`
//     + a `flutter_highlight` syntaxBuilder once a tracker line
//     asks for it.
//   - Defensive: empty / null text falls back to a single space so
//     the bubble still renders with its meta (we never crash on a
//     malformed event).
//   - Links use the body text style so they don't visually compete
//     with the bubble. `onTapLink` is left null — opening external
//     URLs from chat is a separate UX call (M7/M8) and we don't
//     want to silently launch a browser on every accidental tap.
//
// Why a new file (not inline in chat_screen.dart):
//   - chat_screen.dart was already at ~13kB with controller +
//     polling + placeholders. The bubble grows enough with
//     Markdown styling to deserve its own file.
//   - Keeps the next tracker line ("Composer with plain text send")
//     free to extend the screen without touching message rendering.

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_markdown/flutter_markdown.dart';

import 'event.dart';

/// A single chat message bubble.
///
/// Renders the [event.text] body as Markdown. The caller is
/// responsible for filtering to renderable messages (see
/// [ConversationEvent.isRenderableMessage]); this widget never
/// returns an empty `SizedBox`.
class MessageBubble extends StatelessWidget {
  const MessageBubble({
    super.key,
    required this.event,
    this.onRetry,
    this.onDiscard,
  });

  final ConversationEvent event;

  /// T13b — invoked when the user taps Retry on a Failed optimistic
  /// bubble ([event.sendFailed] true). Null for ordinary rows; when null
  /// the Failed affordance row is not shown even if [event.sendFailed] is
  /// set (e.g. in a preview that can't re-send).
  final VoidCallback? onRetry;

  /// T13b — invoked when the user taps Discard on a Failed optimistic
  /// bubble. Null for ordinary rows.
  final VoidCallback? onDiscard;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isUser = event.role == MessageRole.user;
    final isSystem = event.role == MessageRole.system;
    final alignment = isUser ? Alignment.centerRight : Alignment.centerLeft;
    final bubbleColor = isUser
        ? scheme.primaryContainer
        : isSystem
            ? scheme.surfaceContainerHighest
            : scheme.surfaceContainer;
    final textColor = isUser ? scheme.onPrimaryContainer : scheme.onSurface;

    // Build the bubble's stacked content: image attachments first
    // (PRD §6.1 / §7.4 — "Image attachments inline"), then the
    // Markdown text body. Either half may be absent: an
    // attachment-only message has empty text; a plain-text reply
    // has no images. The renderer never emits an empty SizedBox
    // because [ConversationEvent.isRenderableMessage] gates the
    // caller.
    final hasText = (event.text ?? '').trim().isNotEmpty;
    final hasImages = event.imageUrls.isNotEmpty;
    final children = <Widget>[
      if (hasImages)
        _MessageImages(
          key: ValueKey('message-images-${event.id}'),
          imageUrls: event.imageUrls,
        ),
      if (hasImages && hasText) const SizedBox(height: 6),
      // Always render the Markdown body even for an empty string —
      // [_MarkdownBody] substitutes a single space so the renderer
      // doesn't crash. But we only ADD it to the column when the
      // event actually carries some text or carries no images
      // (otherwise an image-only bubble would have a needless
      // padding-only row underneath the picture).
      if (hasText || !hasImages)
        _MarkdownBody(
          text: event.text ?? '',
          textColor: textColor,
        ),
    ];

    final bubble = Align(
      alignment: alignment,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: MediaQuery.of(context).size.width * 0.85,
        ),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            color: bubbleColor,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: children,
          ),
        ),
      ),
    );

    // T13b — a Failed optimistic send (client timeout elapsed with no
    // server echo) renders at FULL opacity with a "Failed to send" line
    // plus Retry / Discard, so a silently-dropped message is recoverable
    // instead of stuck greyed forever. The affordance only shows when the
    // caller wired the callbacks (the live chat list does; a bare preview
    // may not).
    if (event.isOptimistic && event.sendFailed && onRetry != null) {
      return _FailedSend(
        bubble: bubble,
        alignment: alignment,
        onRetry: onRetry!,
        onDiscard: onDiscard,
      );
    }

    // Pending optimistic bubbles render at 60% opacity so the user
    // can tell their message hasn't been confirmed by the server
    // yet (PRD §7.4 tracker "Optimistic UI"). The exact value is
    // not load-bearing — the value-equality reconciliation logic
    // does the real work; the opacity is just a visual cue.
    if (event.isOptimistic) {
      return Opacity(opacity: 0.6, child: bubble);
    }
    return bubble;
  }
}

/// T13b — wraps a Failed optimistic bubble with a "Failed to send" line
/// and Retry / Discard buttons, aligned to the same edge as the bubble
/// (user messages are right-aligned). Stateless: all send/retry state
/// lives on the chat controller.
class _FailedSend extends StatelessWidget {
  const _FailedSend({
    required this.bubble,
    required this.alignment,
    required this.onRetry,
    this.onDiscard,
  });

  final Widget bubble;
  final Alignment alignment;
  final VoidCallback onRetry;
  final VoidCallback? onDiscard;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isRight = alignment == Alignment.centerRight;
    return Column(
      crossAxisAlignment:
          isRight ? CrossAxisAlignment.end : CrossAxisAlignment.start,
      children: <Widget>[
        bubble,
        const SizedBox(height: 4),
        Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(Icons.error_outline, size: 14, color: scheme.error),
            const SizedBox(width: 4),
            Text(
              'Failed to send',
              style: Theme.of(context)
                  .textTheme
                  .bodySmall
                  ?.copyWith(color: scheme.error),
            ),
            const SizedBox(width: 8),
            TextButton(
              key: const ValueKey('optimistic-retry'),
              onPressed: onRetry,
              style: TextButton.styleFrom(
                minimumSize: const Size(0, 32),
                padding: const EdgeInsets.symmetric(horizontal: 8),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              child: const Text('Retry'),
            ),
            if (onDiscard != null)
              TextButton(
                key: const ValueKey('optimistic-discard'),
                onPressed: onDiscard,
                style: TextButton.styleFrom(
                  minimumSize: const Size(0, 32),
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  foregroundColor: scheme.onSurfaceVariant,
                ),
                child: const Text('Discard'),
              ),
          ],
        ),
      ],
    );
  }
}

/// Internal — the Markdown renderer + style sheet. Pulled out so we
/// can keep the bubble shell terse and so future tests can mount
/// only this widget if they want to assert the renderer's output.
class _MarkdownBody extends StatelessWidget {
  const _MarkdownBody({required this.text, required this.textColor});

  final String text;
  final Color textColor;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final base = theme.textTheme.bodyMedium ??
        const TextStyle(fontSize: 14, height: 1.4);
    final bodyStyle = base.copyWith(color: textColor);

    // Code block surface: a subtle tint of the message surface so
    // multi-line snippets are visually distinct without being
    // visually loud. Falls back gracefully on either bubble colour.
    final codeBg = scheme.surfaceContainerHigh;
    final codeFg = scheme.onSurface;
    // Monospace font — the platform default works on both iOS
    // (.SF Mono via 'Menlo') and Android (Roboto Mono via
    // 'monospace'). flutter_markdown will pick the right font for
    // the platform when `fontFamily` is null *and* `fontFamilyFallback`
    // includes monospace candidates.
    const monoFamilies = <String>['Menlo', 'monospace'];

    // `code` is the text style used for BOTH inline `code` spans and
    // fenced ```code``` block text in flutter_markdown 0.7.x — the
    // visual distinction is the surrounding `codeblockDecoration`
    // (a rounded, tinted box) and `codeblockPadding`. There's no
    // separate `codeblock` text style, so we configure monospace +
    // the right colour here once.
    final codeStyle = bodyStyle.copyWith(
      fontFamilyFallback: monoFamilies,
      fontSize: (base.fontSize ?? 14) - 1,
      color: codeFg,
    );

    final style = MarkdownStyleSheet.fromTheme(theme).copyWith(
      p: bodyStyle,
      h1: bodyStyle.copyWith(
          fontSize: (base.fontSize ?? 14) + 6, fontWeight: FontWeight.bold),
      h2: bodyStyle.copyWith(
          fontSize: (base.fontSize ?? 14) + 4, fontWeight: FontWeight.bold),
      h3: bodyStyle.copyWith(
          fontSize: (base.fontSize ?? 14) + 2, fontWeight: FontWeight.bold),
      h4: bodyStyle.copyWith(fontWeight: FontWeight.bold),
      h5: bodyStyle.copyWith(fontWeight: FontWeight.bold),
      h6: bodyStyle.copyWith(fontWeight: FontWeight.bold),
      em: bodyStyle.copyWith(fontStyle: FontStyle.italic),
      strong: bodyStyle.copyWith(fontWeight: FontWeight.bold),
      // Blockquote: readable, lightly tinted callout with a left accent
      // bar — NOT flutter_markdown's harsh default blue box. Text colour
      // stays at the bubble's foreground so it's legible on any bubble bg.
      blockquote: bodyStyle.copyWith(
        color: textColor.withValues(alpha: 0.92),
        height: 1.4,
      ),
      blockquoteDecoration: BoxDecoration(
        color: textColor.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(8),
        border: Border(
          left: BorderSide(color: scheme.primary, width: 3),
        ),
      ),
      blockquotePadding:
          const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      a: bodyStyle.copyWith(
        color: scheme.primary,
        decoration: TextDecoration.underline,
      ),
      listBullet: bodyStyle,
      code: codeStyle,
      // Fenced ```code``` block: bordered, padded, monospaced. The
      // text inside picks up the `code` style above.
      codeblockDecoration: BoxDecoration(
        color: codeBg,
        borderRadius: BorderRadius.circular(8),
      ),
      codeblockPadding: const EdgeInsets.all(10),
      pPadding: EdgeInsets.zero,
    );

    // `selectable: true` so the user can long-press to copy a code
    // block or a snippet of prose. Mobile users routinely paste
    // assistant replies into another app.
    return MarkdownBody(
      data: text.isEmpty ? ' ' : text,
      selectable: true,
      shrinkWrap: true,
      fitContent: true,
      styleSheet: style,
    );
  }
}

/// Inline image renderer for a message's `imageUrls` (PRD §6.1
/// "Image attachments inline"). Handles both:
///   - `data:image/...;base64,...` URLs — used by the composer for
///     locally-picked images (M7 "+ button → image picker → image
///     inline in chat"). Decoded inline via [Image.memory] so no
///     network round-trip is required.
///   - `https://...` URLs — used when the server echoes a hosted
///     image. Rendered via [Image.network] with a small loading /
///     error placeholder so a broken link doesn't take down the
///     bubble.
///
/// Multi-image messages stack vertically with a tight gap, each
/// capped at 240 logical pixels tall so a 4k camera roll photo
/// doesn't blow out the bubble. The user can long-press to view the
/// raw data if they want; full-screen image view + pinch-to-zoom is
/// a future polish iter, not in scope for this tracker line.
class _MessageImages extends StatelessWidget {
  const _MessageImages({super.key, required this.imageUrls});

  final List<String> imageUrls;

  static const double _maxHeight = 240;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final children = <Widget>[];
    for (var i = 0; i < imageUrls.length; i++) {
      final url = imageUrls[i];
      children.add(
        ClipRRect(
          key: ValueKey('message-image-$i'),
          borderRadius: BorderRadius.circular(8),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: _maxHeight),
            child: _buildImage(url, scheme),
          ),
        ),
      );
      if (i + 1 < imageUrls.length) {
        children.add(const SizedBox(height: 4));
      }
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: children,
    );
  }

  Widget _buildImage(String url, ColorScheme scheme) {
    final bytes = _decodeDataUrl(url);
    if (bytes != null) {
      return Image.memory(
        bytes,
        fit: BoxFit.cover,
        gaplessPlayback: true,
        errorBuilder: (context, error, stack) => _errorTile(scheme),
      );
    }
    // Otherwise assume HTTPS / HTTP. flutter_test runs offline so
    // network fetches fail; the [errorBuilder] keeps the bubble
    // intact and the user sees the placeholder.
    if (url.startsWith('http://') || url.startsWith('https://')) {
      return Image.network(
        url,
        fit: BoxFit.cover,
        gaplessPlayback: true,
        errorBuilder: (context, error, stack) => _errorTile(scheme),
        loadingBuilder: (context, child, progress) {
          if (progress == null) return child;
          return _loadingTile(scheme);
        },
      );
    }
    // Unknown scheme — render the placeholder rather than crash.
    return _errorTile(scheme);
  }

  Widget _loadingTile(ColorScheme scheme) {
    return Container(
      height: 96,
      alignment: Alignment.center,
      color: scheme.surfaceContainerHigh,
      child: const SizedBox(
        width: 20,
        height: 20,
        child: CircularProgressIndicator(strokeWidth: 2),
      ),
    );
  }

  Widget _errorTile(ColorScheme scheme) {
    return Container(
      height: 96,
      alignment: Alignment.center,
      color: scheme.surfaceContainerHigh,
      child: Icon(Icons.broken_image_outlined, color: scheme.onSurfaceVariant),
    );
  }

  /// Decode the base64 payload of a `data:image/<type>;base64,<...>`
  /// URL into bytes. Returns null when the URL is not a data-URL or
  /// the payload is malformed — the caller falls back to
  /// [Image.network].
  static Uint8List? _decodeDataUrl(String url) {
    if (!url.startsWith('data:')) return null;
    final commaIdx = url.indexOf(',');
    if (commaIdx <= 0) return null;
    final meta = url.substring(5, commaIdx);
    if (!meta.contains('base64')) return null;
    final payload = url.substring(commaIdx + 1);
    try {
      return base64Decode(payload);
    } catch (_) {
      return null;
    }
  }
}
