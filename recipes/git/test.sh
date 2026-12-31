#!/usr/bin/env bash
set -ex

case "${1-}" in
audit)
	devkit-check-package "${PREFIX}" --package "${PKG_NAME}" --check-redundant-runpath
	;;
git)
	test "$(command -v git)" = "${PREFIX}/bin/git"
	test "$(git --version)" = "git version ${PKG_VERSION}"
	git version --build-options | grep -F 'rust: enabled'
	test "$(git --exec-path)" = "${PREFIX}/lib/devkit/libexec/git-core"
	export GIT_AUTHOR_NAME=devkit
	export GIT_AUTHOR_EMAIL=devkit@example.invalid
	export GIT_COMMITTER_NAME=devkit
	export GIT_COMMITTER_EMAIL=devkit@example.invalid
	mkdir main-repo
	git -C main-repo init --quiet --initial-branch=main
	printf 'main content\n' >main-repo/main.txt
	git -C main-repo add main.txt
	git -C main-repo commit --quiet --message='initial main'
	git -C main-repo grep --perl-regexp -n 'main [[:alpha:]]+' >grep.txt
	grep -F 'main.txt:1:main content' grep.txt
	git -C main-repo worktree add -b second-branch ../main-worktree >worktree.txt 2>&1
	grep -F "new branch 'second-branch'" worktree.txt
	test -f main-worktree/main.txt
	git -C main-repo worktree list --porcelain >worktrees.txt
	grep -Fx "worktree ${PWD}/main-worktree" worktrees.txt
	mkdir subtree-source
	git -C subtree-source init --quiet --initial-branch=main
	printf 'subtree content\n' >subtree-source/subtree.txt
	git -C subtree-source add subtree.txt
	git -C subtree-source commit --quiet --message='initial subtree'
	git -C main-repo subtree add --prefix=subtree ../subtree-source main --squash
	test -f main-repo/subtree/subtree.txt
	git -C main-repo subtree split --prefix=subtree --branch=subtree-split
	git send-email --dump-aliases >send-email.txt
	if git http-fetch >http-fetch.txt 2>&1; then exit 1; else test "$?" -eq 129; fi
	git_dependencies="$(ldd "${PREFIX}/lib/devkit/libexec/git-core/git-remote-http")"
	echo "$git_dependencies" | grep -F 'libcurl.so.4 =>' | grep -F "${PREFIX}/"
	echo "$git_dependencies" | grep -F 'libssl.so.3 =>' | grep -F "${PREFIX}/"
	echo "$git_dependencies" | grep -F 'libcrypto.so.3 =>' | grep -F "${PREFIX}/"
	echo "$git_dependencies" | grep -F 'libz.so.1 =>' | grep -F "${PREFIX}/"
	http_push_dependencies="$(ldd "${PREFIX}/lib/devkit/libexec/git-core/git-http-push")"
	echo "$http_push_dependencies" | grep -F 'libexpat.so.1 =>' | grep -F "${PREFIX}/"
	;;
runtime)
	unset LD_LIBRARY_PATH LD_PRELOAD
	readelf -d "${PREFIX}/bin/git" | grep -F "(RUNPATH)"
	# Pure C Git builds may not need an unwinder. If linked, it must be local.
	git_dependencies="$(ldd "${PREFIX}/bin/git")"
	if grep -F 'libgcc_s.so.1 =>' <<<"$git_dependencies"; then
		grep -F 'libgcc_s.so.1 =>' <<<"$git_dependencies" | grep -F "${PREFIX}/"
	fi
	;;
*)
	printf 'Unknown test: %s\n' "${1-}" >&2
	exit 2
	;;
esac
