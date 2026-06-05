# Flutter deferred-components / Play Core keep rules.
#
# Flutter's embedding references com.google.android.play.core.* (split-install /
# deferred components) but this app does not bundle the Play Core library, so R8
# reports them as "Missing classes" and fails the release build. This app does
# NOT use deferred components, so it is safe to suppress those references.
# See: https://docs.flutter.dev/deployment/android#shrinking-your-code-with-r8
-dontwarn com.google.android.play.core.**
-keep class com.google.android.play.core.** { *; }
