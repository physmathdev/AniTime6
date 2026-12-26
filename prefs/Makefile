TARGET := iphone:clang:latest:6.0
ARCHS := armv7 armv7s

include $(THEOS)/makefiles/common.mk

BUNDLE_NAME = AniTime6Preferences
AniTime6Preferences_FILES = ATRootListController.m
AniTime6Preferences_FRAMEWORKS = UIKit
AniTime6Preferences_PRIVATE_FRAMEWORKS = Preferences
AniTime6Preferences_INSTALL_PATH = /Library/PreferenceBundles
AniTime6Preferences_CFLAGS = -fobjc-arc

include $(THEOS_MAKE_PATH)/bundle.mk