# Source this before building: the versions and where setup.sh puts the tools.
export SM_SWIFT_VERSION=6.4.4 SM_NDK_VERSION=30.0.16248370
export ANDROID_HOME="${ANDROID_HOME:-/opt/android-sdk}"
export ANDROID_NDK_HOME="$ANDROID_HOME/ndk/$SM_NDK_VERSION"
export SM_SWIFT_HOME="${SM_SWIFT_HOME:-/opt/swift-$SM_SWIFT_VERSION}"
export JAVA_HOME="${JAVA_HOME:-$(dirname "$(dirname "$(readlink -f "$(command -v javac)")")")}"
export PATH="$SM_SWIFT_HOME/usr/bin:$ANDROID_HOME/platform-tools:$PATH"
