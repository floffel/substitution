#!/bin/bash
# =============================================================================
# containerized_linux_runner.sh — Run Linux tests in Docker on macOS/Windows
#
# This allows running Flutter Linux desktop integration tests from any host OS
# by executing them inside a Docker container that matches the CI environment.
# =============================================================================

run_containerized_linux_tests() {
    local project_root="$1"
    
    # Create Docker image if it doesn't exist
    create_linux_test_image
    
    # Run tests in container matching GitHub CI environment
    docker run --rm \
        -v "${project_root}:/app" \
        -w /app \
        -e MATRIX_SERVER="${MATRIX_SERVER:-http://host.docker.internal:8008}" \
        -e MATRIX_TEST_USER="${MATRIX_TEST_USER:-testuser1}" \
        -e MATRIX_TEST_PASSWORD="${MATRIX_TEST_PASSWORD:-testpass123}" \
        substitution-linux-test:latest \
        xvfb-run --auto-servernum --server-args="-screen 0 1280x1024x24" \
        ./scripts/test.sh linux --no-docker "$@"
}

create_linux_test_image() {
    # Check if image already exists
    if docker images | grep -q "substitution-linux-test"; then
        return 0
    fi
    
    log_info "Creating Linux test environment Docker image..."
    
    # Create Dockerfile for Flutter + Android testing
    cat > /tmp/Dockerfile.linux-test <<'EOF'
FROM ubuntu:24.04

# Prevent interactive prompts during package installation
ENV DEBIAN_FRONTEND=noninteractive

# Install system dependencies for Flutter and Android SDK.
# libgconf-2-4 no longer exists on Ubuntu 24.04 (and GTK no longer needs it), so it must
# not be listed - apt fails the whole layer otherwise. The -dev packages plus
# clang/lld/cmake/ninja are what `flutter build linux` requires.
RUN apt-get update && apt-get install -y \
    curl \
    git \
    unzip \
    wget \
    xz-utils \
    openjdk-21-jdk \
    clang \
    lld-18 \
    cmake \
    ninja-build \
    pkg-config \
    x11vnc \
    xvfb \
    libgtk-3-dev \
    liblzma-dev \
    libstdc++-12-dev \
    libsecret-1-dev \
    libjsoncpp-dev \
    libsqlite3-dev \
    libgl1-mesa-dev \
    libegl1-mesa-dev \
    libgles2-mesa-dev \
    libblkid-dev \
    libdbus-1-dev \
    libatk1.0-dev \
    libcurl4-openssl-dev \
    libnss3 \
    libx11-xcb1 \
    libxss1 \
    libxtst6 \
    xauth \
    netcat-openbsd \
    && rm -rf /var/lib/apt/lists/*

# Set up xvfb for headless testing
RUN mkdir -p /tmp/.X11-unix && chmod 1777 /tmp/.X11-unix

# flutter_vodozemac (Cargokit plugin) compiles a native Rust library at build time, so the
# image needs a Rust toolchain even though the Flutter SDK itself does not.
RUN curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs \
        | sh -s -- -y --profile minimal --default-toolchain stable
ENV PATH="/root/.cargo/bin:${PATH}"

# flutter_vodozemac builds a Rust library per Android ABI, so the cross targets are needed.
RUN /root/.cargo/bin/rustup target add \
        aarch64-linux-android armv7-linux-androideabi x86_64-linux-android i686-linux-android

# Install Flutter - keep this in sync with the CI pin (the pubspec SDK floor makes older
# Flutter versions fail `flutter pub get`).
RUN curl -fsSL https://storage.googleapis.com/flutter_infra_release/releases/stable/linux/flutter_linux_3.50.1-stable.tar.xz -o flutter.tar.xz \
    && tar xf flutter.tar.xz \
    && rm flutter.tar.xz

ENV PATH="/flutter/bin:${PATH}"

# Enable Linux desktop support
RUN flutter config --enable-linux-desktop

# Set Android SDK environment variables
ENV ANDROID_SDK_ROOT="/opt/android-sdk"
ENV ANDROID_HOME="/opt/android-sdk"

# Install Android SDK command-line tools
RUN mkdir -p /opt/android-sdk/cmdline-tools \
    && cd /opt/android-sdk/cmdline-tools \
    && wget -q https://dl.google.com/android/repository/commandlinetools-linux-13114758_latest.zip \
    && unzip -q commandlinetools-linux-13114758_latest.zip \
    && rm commandlinetools-linux-13114758_latest.zip \
    && mkdir latest \
    && mv cmdline-tools/* latest/ 2>/dev/null || true \
    && rm -rf cmdline-tools

ENV PATH="${PATH}:/opt/android-sdk/platform-tools:/opt/android-sdk/cmdline-tools/latest/bin"

# Install the Android SDK packages the app builds against. compileSdk is 37 and Android 17
# ships minor SDKs, so the platform is `android-37.0`; anything below 37 fails with
# "androidx.core requires ... compile against version 37 or later". The NDK is left out -
# Flutter downloads its pinned version on demand (licenses are accepted above).
RUN yes | sdkmanager --licenses || true
RUN sdkmanager "platform-tools" \
    "build-tools;37.0.0" \
    "platforms;android-37.0"

# Install Docker CLI and docker-compose
# get.docker.com/builds/... is gone (403); the static CLI bundles live under download.docker.com.
RUN curl -fsSL https://download.docker.com/linux/static/stable/x86_64/docker-27.3.1.tgz -o docker.tgz \
    && tar xzf docker.tgz \
    && mv docker/* /usr/local/bin/ \
    && rm docker.tgz

# Create working directory
WORKDIR /app

# Set permissions for Docker socket access
RUN groupadd -f docker && usermod -aG docker \$USER || true

CMD ["/bin/bash"]
EOF
    
    # Build the image
    docker build -f /tmp/Dockerfile.linux-test -t substitution-linux-test:latest /tmp/ 2>/dev/null
    
    # Clean up temp Dockerfile
    rm -f /tmp/Dockerfile.linux-test
    
    log_info "Linux test environment ready"
}

# Check if we're already in a container
is_running_in_container() {
    [[ -f /.dockerenv ]]
}

# Main entry point
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    if is_running_in_container; then
        log_info "Already running in container, executing Linux tests directly"
        # We're inside the container already - just run the tests
        cd /app || exit 1
        
        # Set up xvfb for headless operation
        export DISPLAY=:99.0
        export NO_AT_BRIDGE=1
        
        # Run the actual test script
        ./scripts/test.sh linux --no-docker "$@"
    else
        # We're on the host OS - use Docker to run tests
        project_root=$(pwd)
        log_info "Running Linux tests in Docker container..."
        run_containerized_linux_tests "$project_root" "$@"
    fi
fi
