TARGET = iphone:clang:16.5:14.0
ARCHS = arm64e arm64
INSTALL_TARGET_PROCESSES = 

include $(THEOS)/makefiles/common.mk

TOOL_NAME = yhagent

yhagent_FILES = src/main.m
yhagent_CFLAGS = -fobjc-arc
yhagent_FRAMEWORKS = Foundation CoreGraphics ImageIO
yhagent_CODESIGN_FLAGS = -Slayout/entitlements.plist
yhagent_INSTALL_PATH = /usr/bin

include $(THEOS_MAKE_PATH)/tool.mk