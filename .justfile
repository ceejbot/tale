BINNAME := "tale"
RELATIVE_TAP_PATH := "../../../homebrew-tap/"

_help:
	just -l

# Run all tests using nextest.
test:
	cargo nextest run

# Run the same checks we run in CI. Requires nightly.
ci: test
	cargo clippy
	cargo +nightly fmt --check

# Format with nightly.
fmt:
	cargo +nightly fmt

# Ask for clippy's opinion.
lint:
	cargo clippy --fix
	cargo +nightly fmt

# Install required tools
setup:
	brew tap ceejbot/tap
	brew install fzf cargo-nextest tomato semver-bump hyperfine
	rustup install nightly

# Preview what the next changelog will look like.
changelog-preview BUMP:
	#!/usr/bin/env bash
	set -e
	current=$(tomato get package.version Cargo.toml)
	version=$(semver-bump {{BUMP}} "$current")
	echo "Preview of changelog for v${version}:"
	echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
	git-cliff --tag "v${version}" --unreleased

# Tag a new version for release with changelog update.
version BUMP:
	#!/usr/bin/env bash
	set -e
	current=$(tomato get package.version Cargo.toml)
	version=$(semver-bump {{BUMP}} "$current")

	echo "Preparing release v${version}..."

	# Generate changelog for the new version
	echo "Generating changelog entries..."
	git-cliff --tag "v${version}" --unreleased --prepend CHANGELOG.md

	# Show the generated changelog section for review
	echo "New changelog entries:"
	cat CHANGELOG.md
	echo ""

	# Update version in Cargo.toml
	tomato set package.version "$version" Cargo.toml &> /dev/null
	cargo generate-lockfile

	# Ask for confirmation
	read -p "Does the changelog look good? (y/N): " -n 1 -r
	echo
	if [[ $REPLY =~ ^[Yy]$ ]]; then
		# Commit everything and tag
		git add Cargo.toml Cargo.lock CHANGELOG.md
		git commit -m "v${version}"
		git tag "v${version}"
		echo "Release tagged for version v${version}"
		echo ""
		echo "Next steps:"
		echo "  • Review the tag: git show v${version}"
		echo "  • Push when ready: git push && git push --tags"
		echo "  • Publish on crates.io: cargo publish"
		echo "  • The workflow creates a release here"
	else
		# Revert changes
		echo "❌ Reverting changes..."
		git checkout -- Cargo.toml Cargo.lock CHANGELOG.md
		echo "Version bump cancelled. You can edit CHANGELOG.md manually and run again."
		exit 1
	fi

# Release by hand instead of in action.
release:
	#!/usr/bin/env bash
	set -e

	mkdir -p dist
	cd dist
	tag=$(git describe --tags --abbrev=0)
	# fails if this already exists
	release_url=$(gh release create "$tag" --generate-notes)

	for target in "aarch64-apple-darwin" "x86_64-apple-darwin"; do
		cargo +stable build --release --target $target
		tar czf {{ BINNAME }}-$target.tar.gz --strip-components=2  target/$target/release/{{ BINNAME }}
		gh release upload "$tag" "{{ BINNAME }}-$target.tar.gz"
		sha256sum {{ BINNAME }}-$target.tar.gz > {{ BINNAME }}-"$target".tar.gz.sha256
		gh release upload "$tag" "{{ BINNAME }}-$target.tar.gz.sha256"
	done
	formula_file=$(formulaic ../Cargo.toml)
	mv dist/$formula_file {{RELATIVE_TAP_PATH}}/Formula/
	cd {{RELATIVE_TAP_PATH}} || exit
	git add Formula/$(basename $formula_file)
	git commit -m "$(basename -s .rb $formula_file) $tag"


# The bench recipe equires hyperfine. It generates any missing fixtures
# deterministically. Compare runs only against numbers from the same machine.

# End-to-end benchmark of the release binary over the big fixtures.
bench RUNS="10" WARMUP="2":
	#!/usr/bin/env bash
	set -e
	cargo build --release
	for fixture in test_mixed_1000000_lines.log test_canonical_120000_lines.log test_message_10000_lines.log; do
		if [ ! -f "fixtures/benchmarks/$fixture" ]; then
			echo "Missing fixtures/benchmarks/$fixture; generating..."
			python3 scripts/generate_test_data.py
			break
		fi
	done
	T=target/release/{{BINNAME}}
	hyperfine --shell=default --warmup {{WARMUP}} --runs {{RUNS}} --style basic \
		-n "mixed-1M"      "$T fixtures/benchmarks/test_mixed_1000000_lines.log > /dev/null" \
		-n "canonical-120k" "$T fixtures/benchmarks/test_canonical_120000_lines.log > /dev/null" \
		-n "message-10k"   "$T fixtures/benchmarks/test_message_10000_lines.log > /dev/null"

# Reproduce the README headline stat.
bench-readme:
	#!/usr/bin/env bash
	set -e
	cargo build --release
	FIXTURE=fixtures/benchmarks/test_mixed_1000000_lines.log
	if [ ! -f "$FIXTURE" ]; then
		echo "Generating $FIXTURE ..."
		python3 scripts/generate_test_data.py
	fi
	LINES=$(wc -l < "$FIXTURE" | tr -d ' ')
	OUT=$(mktemp)
	/usr/bin/time -l target/release/{{BINNAME}} "$FIXTURE" > /dev/null 2>"$OUT"
	REAL=$(awk '/ real/ {print $1}' "$OUT")
	RSS=$(awk '/maximum resident set size/ {print $1}' "$OUT")
	rm -f "$OUT"
	awk -v lines="$LINES" -v secs="$REAL" -v rss="$RSS" \
		'BEGIN { printf "README stat: %d lines in %ss -> %.0fK lines/sec, peak RSS %.1f MiB\n", lines, secs, lines/secs/1000, rss/1048576 }'


# (Ignore the idle tokio workers in cvwait; read "top of stack" first.)

# Sample the release binary on a big fixture and print hot code paths.
profile DURATION="2":
	#!/usr/bin/env bash
	set -e
	cargo build --release
	TARGET_BENCH=fixtures/benchmarks/test_mixed_1000000_lines.log
	target/release/{{BINNAME}} "$TARGET_BENCH" > /dev/null 2>&1 &
	PID=$!
	sleep 0.3
	sample $PID {{DURATION}} -file /tmp/tale-profile.txt
	wait $PID
	echo "=== top of stack ==="
	sed -n '/Sort by top of stack/,$p' /tmp/tale-profile.txt | sed -n '2,25p'
