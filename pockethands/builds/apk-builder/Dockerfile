# apk-builder — server-side one-shot APK build container (GoCode "Install" feature)
#
# Purpose (PRD §3.1): clone a user's GitHub/GitLab repo and produce a RELEASE
# Android APK — `flutter build apk --release` for Flutter apps, or native Gradle
# `./gradlew assembleRelease` for Java/Kotlin Android — then the container is
# destroyed. Launched as a disposable, resource-capped, NON-ROOT container per
# build (reusing docker_sandbox_service.containers.run), one build at a time.
#
# Deliberately NOT an mcp-catalog entry: the catalog validator forbids the disk
# footprint / privileges a release build wants, and is meant for long-running
# MCP servers (PRD §3.1). This image is built once, versioned `apk-builder:vN`,
# and cached on the host (multi-GB — Android SDK + Flutter + JDK).
#
# EVERY external version is PINNED (no `:latest` image tags, explicit SDK build
# numbers, a Flutter release tag, a Gradle version) so a rebuild is reproducible.
# To bump any tool, change the ARG below and rebuild a new `apk-builder:vN`.

# ---- base: Eclipse Temurin JDK 17 (Debian/Ubuntu jammy), pinned patch ----
FROM eclipse-temurin:17.0.13_11-jdk-jammy

# Single place to pin/bump every external dependency.
#   - ANDROID_CMDLINE_TOOLS_VERSION 11076708 == cmdline-tools 11.0
#   - ANDROID_PLATFORM android-34 / build-tools 34.0.0 == compileSdk 34 (AGP 8.x)
#   - FLUTTER_VERSION matches the local dev tooling (PRD §1.3: Flutter 3.44.1)
#   - GRADLE_VERSION is a system fallback; repos with a ./gradlew wrapper use that
ARG ANDROID_CMDLINE_TOOLS_VERSION=11076708
ARG ANDROID_PLATFORM=android-34
ARG ANDROID_BUILD_TOOLS=34.0.0
ARG FLUTTER_VERSION=3.44.1
ARG GRADLE_VERSION=8.7

ENV DEBIAN_FRONTEND=noninteractive \
    ANDROID_SDK_ROOT=/opt/android-sdk \
    ANDROID_HOME=/opt/android-sdk \
    FLUTTER_ROOT=/opt/flutter \
    PUB_CACHE=/opt/pub-cache \
    GRADLE_USER_HOME=/opt/gradle-cache

# ---- OS deps (curl/unzip/git for fetches; mesa/xz for the Flutter toolchain) ----
RUN apt-get update && apt-get install -y --no-install-recommends \
        curl unzip git ca-certificates xz-utils libglu1-mesa \
    && rm -rf /var/lib/apt/lists/*

# ---- Android SDK command-line tools (pinned build number) ----
RUN mkdir -p ${ANDROID_SDK_ROOT}/cmdline-tools && \
    curl -fSL "https://dl.google.com/android/repository/commandlinetools-linux-${ANDROID_CMDLINE_TOOLS_VERSION}_latest.zip" \
        -o /tmp/cmdline-tools.zip && \
    unzip -q /tmp/cmdline-tools.zip -d ${ANDROID_SDK_ROOT}/cmdline-tools && \
    mv ${ANDROID_SDK_ROOT}/cmdline-tools/cmdline-tools ${ANDROID_SDK_ROOT}/cmdline-tools/latest && \
    rm /tmp/cmdline-tools.zip

ENV PATH=${PATH}:${ANDROID_SDK_ROOT}/cmdline-tools/latest/bin:${ANDROID_SDK_ROOT}/platform-tools

# ---- accept ALL SDK licenses (baked) + install pinned SDK packages ----
# `yes | sdkmanager --licenses` writes the license-hash files so no build ever
# stalls on an interactive license prompt (T-IA1: "accept-licenses baked").
RUN yes | sdkmanager --licenses >/dev/null && \
    sdkmanager --install \
        "platform-tools" \
        "platforms;${ANDROID_PLATFORM}" \
        "build-tools;${ANDROID_BUILD_TOOLS}" >/dev/null

# ---- system Gradle (pinned) — fallback for native repos with no ./gradlew ----
RUN curl -fSL "https://services.gradle.org/distributions/gradle-${GRADLE_VERSION}-bin.zip" \
        -o /tmp/gradle.zip && \
    unzip -q /tmp/gradle.zip -d /opt && \
    rm /tmp/gradle.zip && \
    ln -s /opt/gradle-${GRADLE_VERSION}/bin/gradle /usr/local/bin/gradle

# ---- Flutter stable, pinned to a release tag (shallow clone) ----
RUN git clone --depth 1 --branch ${FLUTTER_VERSION} \
        https://github.com/flutter/flutter.git ${FLUTTER_ROOT}
ENV PATH=${PATH}:${FLUTTER_ROOT}/bin

# Warm Flutter: download the bundled Dart SDK + Android artifacts, disable
# telemetry/animations (CI), and accept the Android licenses through Flutter too.
# `|| true` on the license step keeps the build deterministic even if the prompt
# stream closes early — the sdkmanager step above is the authoritative accept.
RUN git config --global --add safe.directory ${FLUTTER_ROOT} && \
    flutter config --no-analytics --no-cli-animations && \
    flutter --version && \
    (yes | flutter doctor --android-licenses >/dev/null 2>&1 || true) && \
    flutter precache --android --no-ios --no-web --no-linux --no-windows --no-macos --no-fuchsia

# ---- non-root build user ----
# All toolchain + cache dirs are chowned to uid 10001 so a non-root build can
# resolve pub/gradle deps and write the APK without touching the host as root.
RUN useradd -m -u 10001 -s /bin/bash builder && \
    mkdir -p ${PUB_CACHE} ${GRADLE_USER_HOME} /workspace && \
    chown -R 10001:10001 \
        ${ANDROID_SDK_ROOT} ${FLUTTER_ROOT} ${PUB_CACHE} ${GRADLE_USER_HOME} /workspace

USER 10001:10001
WORKDIR /workspace

# The orchestrator bind-mounts the per-user temp checkout at /workspace (RW) and
# runs the build command inside the detected module dir, e.g.:
#   flutter build apk --release           (Flutter)
#   ./gradlew assembleRelease             (native Java/Kotlin)
# then copies out app/build/outputs/.../*.apk and destroys the container.
CMD ["bash"]
