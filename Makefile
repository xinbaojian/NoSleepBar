SHELL := /bin/zsh

APP_NAME := NoSleepBar
APP_BUNDLE := $(APP_NAME).app
PLIST := Resources/Info.plist
DIST_DIR := dist
REPO_URL := https://github.com/xinbaojian/NoSleepBar

ARCHS ?= arm64 x86_64
VERSION ?=
BUMP ?=
DRY_RUN ?= 0
ALLOW_BRANCH ?= 0

.DEFAULT_GOAL := help
.PHONY: help build dmg install clean release

help: ## 显示可用命令与发版用法
	@printf "NoSleepBar 构建与发版工具\n\n"
	@printf "常用目标:\n"
	@printf "  make build                     编译并签名 %s（默认架构: %s）\n" "$(APP_BUNDLE)" "$(ARCHS)"
	@printf "  make dmg [VERSION=x.y.z]       打包 DMG 到 %s/%s-<version>.dmg\n" "$(DIST_DIR)" "$(APP_NAME)"
	@printf "  make install                   编译并安装到 /Applications/%s\n" "$(APP_BUNDLE)"
	@printf "  make clean                     清理构建与打包产物\n"
	@printf "  make release                   自动计算版本、打 Tag 并推送触发 GitHub Actions 发版\n\n"
	@printf "发版示例:\n"
	@printf "  make release                   首次发版使用 Info.plist 版本，后续自动递增 patch\n"
	@printf "  make release VERSION=1.2.0     指定版本号（支持 1.2.0 或 v1.2.0）\n"
	@printf "  make release BUMP=minor        按语义化版本递增（patch / minor / major）\n"
	@printf "  make release DRY_RUN=1         预演发版流程，不修改文件、不打 Tag、不推送\n"

build: ## 编译并组装 Universal App Bundle
	@ARCHS="$(ARCHS)" VERSION="$(VERSION)" ./build.sh

dmg: ## 编译并打包为 macOS DMG（含 Applications 快捷方式）
	@set -euo pipefail; \
	RAW_VER="$(VERSION)"; \
	if [[ -n "$$RAW_VER" ]]; then \
		DMG_VER="$${RAW_VER#v}"; \
	else \
		DMG_VER="$$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$(PLIST)")"; \
	fi; \
	ARCHS="$(ARCHS)" VERSION="$$DMG_VER" ./build.sh; \
	mkdir -p "$(DIST_DIR)"; \
	DMG_PATH="$(DIST_DIR)/$(APP_NAME)-$$DMG_VER.dmg"; \
	STAGING="$$(mktemp -d)"; \
	trap 'rm -rf "$$STAGING"' EXIT; \
	echo "==> 准备 DMG 内容"; \
	ditto "$(APP_BUNDLE)" "$$STAGING/$(APP_BUNDLE)"; \
	ln -s /Applications "$$STAGING/Applications"; \
	echo "==> 打包 DMG: $$DMG_PATH"; \
	rm -f "$$DMG_PATH"; \
	ATTEMPT=1; \
	while true; do \
		if hdiutil create \
			-volname "$(APP_NAME)" \
			-srcfolder "$$STAGING" \
			-ov \
			-format UDZO \
			-imagekey zlib-level=9 \
			"$$DMG_PATH"; then \
			break; \
		fi; \
		if (( ATTEMPT >= 3 )); then \
			echo "错误: hdiutil create 重试 3 次后仍失败" >&2; \
			exit 1; \
		fi; \
		echo "hdiutil create 遇到临时占用，2 秒后进行第 $$((ATTEMPT + 1)) 次尝试..." >&2; \
		sleep 2; \
		ATTEMPT=$$((ATTEMPT + 1)); \
	done; \
	echo "==> DMG 打包完成"; \
	ls -lh "$$DMG_PATH"; \
	shasum -a 256 "$$DMG_PATH"

install: build ## 安装到本地 /Applications
	@set -euo pipefail; \
	echo "==> 安装到 /Applications/$(APP_BUNDLE)"; \
	rm -rf "/Applications/$(APP_BUNDLE)"; \
	ditto "$(APP_BUNDLE)" "/Applications/$(APP_BUNDLE)"; \
	echo "==> 已安装: /Applications/$(APP_BUNDLE)"

clean: ## 清理构建与打包产物
	@rm -rf .build "$(APP_BUNDLE)" "$(DIST_DIR)"
	@echo "==> 已清理 .build、$(APP_BUNDLE)、$(DIST_DIR)"

release: ## 校验状态、同步版本、打 Tag 并推送以触发 Workflow 打包发布 DMG
	@set -euo pipefail; \
	if ! git rev-parse --is-inside-work-tree >/dev/null 2>&1; then \
		echo "错误: 当前目录不是 Git 仓库" >&2; \
		exit 1; \
	fi; \
	if [[ -n "$(VERSION)" && -n "$(BUMP)" ]]; then \
		echo "错误: VERSION 与 BUMP 不能同时指定" >&2; \
		exit 1; \
	fi; \
	if [[ -n "$$(git status --porcelain)" ]]; then \
		echo "错误: 工作区存在未提交改动，请先提交或暂存后再发版" >&2; \
		git status --short >&2; \
		exit 1; \
	fi; \
	BRANCH="$$(git rev-parse --abbrev-ref HEAD)"; \
	if [[ "$$BRANCH" == "HEAD" ]]; then \
		echo "错误: 当前处于 detached HEAD 状态，请先切换到发布分支（如 main）" >&2; \
		exit 1; \
	fi; \
	if [[ "$$BRANCH" != "main" && "$(ALLOW_BRANCH)" != "1" ]]; then \
		echo "错误: 当前分支为 $$BRANCH（默认仅允许在 main 分支发版；如需放行请加 ALLOW_BRANCH=1）" >&2; \
		exit 1; \
	fi; \
	echo "==> 同步远端分支与标签"; \
	git fetch origin --tags; \
	if git rev-parse --verify "origin/$$BRANCH" >/dev/null 2>&1; then \
		BEHIND="$$(git rev-list --count "HEAD..origin/$$BRANCH")"; \
		if (( BEHIND > 0 )); then \
			echo "错误: 本地分支 $$BRANCH 落后 origin/$$BRANCH 共 $$BEHIND 个提交，请先 git pull" >&2; \
			exit 1; \
		fi; \
	fi; \
	PLIST_VER="$$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$(PLIST)")"; \
	LATEST_TAG="$$(git -c versionsort.suffix=- tag -l 'v*' --sort=-v:refname | sed -n '1p')"; \
	bump_semver() { \
		local base="$$1" kind="$$2" core major minor patch; \
		core="$${base%%-*}"; \
		IFS=. read -r major minor patch <<< "$$core"; \
		if [[ ! "$$major" =~ '^[0-9]+$$' || ! "$$minor" =~ '^[0-9]+$$' || ! "$$patch" =~ '^[0-9]+$$' ]]; then \
			echo "错误: 无法基于非语义化版本号 $$base 进行递增" >&2; \
			exit 1; \
		fi; \
		case "$$kind" in \
			patch) echo "$$major.$$minor.$$((patch + 1))" ;; \
			minor) echo "$$major.$$((minor + 1)).0" ;; \
			major) echo "$$((major + 1)).0.0" ;; \
			*) echo "错误: 不支持的 BUMP=$$kind（仅支持 patch / minor / major）" >&2; exit 1 ;; \
		esac; \
	}; \
	if [[ -n "$(VERSION)" ]]; then \
		TARGET_VER="$(VERSION)"; \
		TARGET_VER="$${TARGET_VER#v}"; \
	elif [[ -n "$(BUMP)" ]]; then \
		BASE_VER="$$PLIST_VER"; \
		if [[ -n "$$LATEST_TAG" ]]; then BASE_VER="$${LATEST_TAG#v}"; fi; \
		TARGET_VER="$$(bump_semver "$$BASE_VER" "$(BUMP)")"; \
	else \
		if [[ -z "$$LATEST_TAG" ]]; then \
			TARGET_VER="$$PLIST_VER"; \
		else \
			HEAD_TAGS="$$(git tag --points-at HEAD 'v*' | tr '\n' ' ' | sed 's/ $$//')"; \
			if [[ -n "$$HEAD_TAGS" ]]; then \
				echo "错误: 当前提交已存在发布标签 ($$HEAD_TAGS)，无新增提交可发版；如仍需发版请显式指定 VERSION=x.y.z" >&2; \
				exit 1; \
			fi; \
			if ! git rev-parse -q --verify "refs/tags/v$$PLIST_VER" >/dev/null 2>&1; then \
				TARGET_VER="$$PLIST_VER"; \
			else \
				TARGET_VER="$$(bump_semver "$${LATEST_TAG#v}" patch)"; \
			fi; \
		fi; \
	fi; \
	if [[ ! "$$TARGET_VER" =~ '^[0-9]+\.[0-9]+\.[0-9]+([-.][0-9A-Za-z.]+)?$$' ]]; then \
		echo "错误: 非法版本号 '$$TARGET_VER'（期望格式如 1.0.0 或 1.0.0-beta.1）" >&2; \
		exit 1; \
	fi; \
	TAG="v$$TARGET_VER"; \
	if git rev-parse -q --verify "refs/tags/$$TAG" >/dev/null 2>&1; then \
		echo "错误: 标签 $$TAG 已存在，请更换版本号" >&2; \
		exit 1; \
	fi; \
	echo "==> 发版计划"; \
	echo "    分支:       $$BRANCH ($$(git rev-parse --short HEAD))"; \
	echo "    最新标签:   $${LATEST_TAG:-（无）}"; \
	echo "    Info.plist: $$PLIST_VER -> $$TARGET_VER"; \
	echo "    目标标签:   $$TAG"; \
	if [[ "$(DRY_RUN)" == "1" ]]; then \
		echo "==> [DRY_RUN=1] 校验通过，未执行写入、打标签或推送"; \
		exit 0; \
	fi; \
	if [[ "$$PLIST_VER" != "$$TARGET_VER" ]]; then \
		CUR_BUILD="$$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$(PLIST)")"; \
		if [[ "$$CUR_BUILD" =~ '^[0-9]+$$' ]]; then \
			NEXT_BUILD=$$((CUR_BUILD + 1)); \
		else \
			NEXT_BUILD=1; \
		fi; \
		echo "==> 更新 $(PLIST): 版本 $$TARGET_VER (build $$NEXT_BUILD)"; \
		/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $$TARGET_VER" "$(PLIST)"; \
		/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $$NEXT_BUILD" "$(PLIST)"; \
		git add "$(PLIST)"; \
		git commit -m "chore(release): $$TAG"; \
	fi; \
	echo "==> 创建附注标签 $$TAG"; \
	git tag -a "$$TAG" -m "Release $$TAG"; \
	echo "==> 推送分支 $$BRANCH 与标签 $$TAG 到 origin"; \
	if ! git push --atomic origin "$$BRANCH" "$$TAG"; then \
		echo "错误: 推送失败，本地标签 $$TAG 尚未推送到远端。检查网络/权限后可执行:" >&2; \
		echo "  git push --atomic origin $$BRANCH $$TAG" >&2; \
		echo "或撤销本地标签: git tag -d $$TAG" >&2; \
		exit 1; \
	fi; \
	echo "==> 已触发发版 Workflow"; \
	echo "    Actions: $(REPO_URL)/actions"; \
	echo "    Release: $(REPO_URL)/releases/tag/$$TAG"
