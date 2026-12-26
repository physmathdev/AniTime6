TARGET := iphone:clang:latest:6.0
ARCHS := armv7 armv7s
INSTALL_TARGET_PROCESSES = SpringBoard

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = AniTime6
AniTime6_FILES = Tweak.xm
AniTime6_FRAMEWORKS = Foundation UIKit CoreGraphics QuartzCore ImageIO
AniTime6_LIBRARIES = substrate

SUBPROJECTS += prefs

include $(THEOS_MAKE_PATH)/tweak.mk
include $(THEOS_MAKE_PATH)/aggregate.mk
