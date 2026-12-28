load("@build_bazel_rules_swift//swift:swift.bzl", "swift_library")
load("@rules_cc//cc:objc_library.bzl", "objc_library")

swift_library(
    name = "Emotion",
    module_name = "Emotion",
    srcs = glob([
        "Sources/**/*.swift",
    ]),
    deps = [
        "//submodules/AccountContext:AccountContext",
        "//submodules/SSignalKit/SwiftSignalKit:SwiftSignalKit",
        "//submodules/Postbox:Postbox",
        "//submodules/TelegramAudio:TelegramAudio",
        "//submodules/TelegramCore:TelegramCore",
    ],
    visibility = [
        "//visibility:public",
    ],
)

objc_library(
    name = "SigningCheckMain",
    srcs = [
        "SigningCheck/main.m",
    ],
    visibility = [
        "//Telegram:__pkg__",
    ],
)
