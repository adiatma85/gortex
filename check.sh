#!/bin/bash
# A save in a linked worktree whose parse is late publishes the file as soon as the parse is done (HEAD~1).
# Part 1: everything compiles, the new tests, each fails without what it is for, neighbouring tests, linter. Parts 2 and 3: the whole indexer package, one half each.
# Part 4: the whole package of the tools.
set -uo pipefail
export LC_ALL=C
step() { echo "== $(date '+%T') $*"; }
echo "processor: $(grep -m1 'model name' /proc/cpuinfo | cut -d: -f2-), $(nproc) of them"; go version
NEW=$(git rev-parse 'HEAD~1'); FIRST=$(git rev-parse "$NEW^1"); T=$(mktemp -d); bad=0; PART=${PART:-1}
echo "commit under test: $NEW"; git log --format='  %h %s' --no-walk=unsorted "$NEW" "$FIRST"
RACE=(-race '-gcflags=modernc.org/sqlite/lib=-race=false' '-gcflags=modernc.org/libc/...=-race=false')
ST=./internal/indexer; M=./internal/mcp
result() { echo "RESULT $1: $2"; [ "$2" = "${2#FAIL}" ] || bad=1; }
around() { grep -E '^ *--- FAIL|^FAIL|panic:' "$1" | head -40; echo "---- the output around the failures"; grep -nE -B25 -A12 '^ *--- FAIL|panic:|\[build failed\]|DATA RACE|^[^ ]+\.go:[0-9]+:[0-9]+:' "$1" | cut -c1-600 | head -300; }
green() { # name, least number of passed tests, arguments
  local n=$1 least=$2 t=$SECONDS; shift 2
  go test -v -count=1 "$@" > $T/out.txt 2>&1; local rc=$? p; p=$(grep -c '^ *--- PASS' $T/out.txt)
  if [ $rc = 0 ] && [ "$p" -ge "$least" ]; then result "$n" "PASS, $p passed, $(grep -c '^ *--- SKIP' $T/out.txt) skipped, $((SECONDS-t)) s"
  else result "$n" "FAIL, code $rc, $p passed, $((SECONDS-t)) s"; around $T/out.txt; fi
}
red() { # name, the tests that must fail (exactly these), a text that must be in the output, arguments
  local n=$1 want=$2 text=$3 got w missing=""; shift 3
  go test -v -count=1 "$@" > $T/out.txt 2>&1; got=$(grep -oE '^ *--- FAIL: [^ ]+' $T/out.txt | sed 's/.*: //' | sort | tr '\n' ' ')
  for w in $want; do case " $got" in *" $w "*) ;; *) missing="$missing $w";; esac; done
  if [ -n "$missing" ]; then result "$n" "FAIL, these passed or did not run:$missing"; tail -60 $T/out.txt | cut -c1-600
  elif [ -z "${MORE:-}" ] && [ "$(echo $got | wc -w)" != "$(echo $want | wc -w)" ]; then result "$n" "FAIL, others failed too"
  elif ! grep -qF "$text" $T/out.txt; then result "$n" "FAIL, they fail for another reason"; tail -60 $T/out.txt | cut -c1-600
  else result "$n" "PASS, the tests fail as they should"; fi
  echo "  failed: $got"
  grep -E '^ *(Error|Messages|expected|actual) *:|_test.go:[0-9]+: ' $T/out.txt | cut -c1-260 | sort | uniq -c | head -24
}
back() { git checkout -q HEAD -- .; }
complete() { # group of the runner of a pull request
  local t=$SECONDS rc; step "$1"
  TEST_RACE=true GORTEX_TEST_DEEP=1 go run ./scripts/ci-test --partition "$1" > $T/out.txt 2>&1; rc=$?
  if [ $rc = 0 ]; then result "complete package, $1" "PASS, the runner says: $(grep -oE 'runs [0-9]+ tests' $T/out.txt | head -4 | paste -sd, -), $((SECONDS-t)) s"
  else result "complete package, $1" "FAIL, code $rc: $(grep -oE -- '--- FAIL: [^ ]+' $T/out.txt | sort -u | cut -c11- | tr '\n' ' ')"
    grep -vE 'store_sqlite: |^=== (RUN|PAUSE|CONT)|"level":"(debug|info)"' $T/out.txt | grep -B 40 -A 6 -E -- '--- FAIL|panic:|DATA RACE' | cut -c1-600 | tail -n 400; fi
}
without() { # what is switched off, file, perl expression, the tests that must fail, a text in the output, arguments
  local n=$1 f=$2 e=$3; shift 3
  perl -0pi -e "$e" "$f"
  if git diff --quiet; then result "$n" "FAIL, nothing was switched off"; else git diff -U0 | grep -E '^[-+][^-+]'; red "$n" "$@"; fi
  back
}
L=$M/source_projection_late.go
READ=TestLinkedReadsFindASaveParsedAfterItsDeadline; ORDER=TestLateParseNeverPublishesOutdatedText
OWNER=TestLateProjectionReplacesOnlyTheOwnerItSaw; PARSE=TestProjectWriteLateDeliversAfterTheDeadline
case $PART in
1)
  step "format, everything compiles"
  out=$(git diff --name-only "$FIRST" "$NEW" -- '*.go' | xargs gofmt -l); [ -z "$out" ] && result format PASS || result format "FAIL, $out"
  go build ./... > $T/vet.txt 2>&1 && result "all of it builds" PASS || { result "all of it builds" FAIL; head -40 $T/vet.txt; }
  go vet $ST $M > $T/vet.txt 2>&1 && result "vet" PASS || { result "vet" FAIL; head -40 $T/vet.txt; }
  step "the new tests"
  green "the new tests, ten times, race" 70 "${RACE[@]}" -timeout 30m -count=10 $ST $M -run "^($READ|$ORDER|$OWNER|$PARSE)\$"
  step "each one fails without what it is for"
  without "without publishing the late parse" $L 's/(\tentry := prepared\.late\(\)\n)/$1\tif entry != nil {\n\t\treturn ""\n\t}\n/' "$READ" "symbol not found: repo/edit.go::LateSave" $M -run "^$READ\$"
  without "without reading the file again" $L 's/if reason != "" \{/if reason != "" \&\& entry == nil {/' "$ORDER $ORDER/written_outside" "does not contain" $M -run "^$ORDER\$/^written_outside\$"
  without "without asking for the rebuild" $L 's/if published \{/if published \&\& entry == nil {/' "$ORDER $ORDER/worktree_rebuilt" "does not contain" $M -run "^$ORDER\$/^worktree_rebuilt\$"
  without "without asking for the owner" $M/pending_projection.go 's/if current != observed\.entry [^\n]*\{/if current != nil \&\& current == e {/' "$OWNER" "in chain" $M -run "^$OWNER\$"
  without "with the time limit of the save for the parse" $ST/project_source.go 's/\tif keepLate \{\n(\t\t\/\/ The deadline then ends)/\tif keepLate \&\& idx == nil {\n$1/' "$PARSE" "not to be nil" $ST -run "^$PARSE\$"
  without "with the late parse handed to the patch" $ST/project_source.go 's/project\(finished\.result, false\)/project(finished.result, true)/' "$PARSE" "Should be zero" $ST -run "^$PARSE\$"
  step "neighbouring tests"
  green "tests of prepared files and linked worktrees, race" 60 "${RACE[@]}" -timeout 40m $ST $M -run 'Project(ion|ed|Source|Write)|Linked|Handoff'
  step "linter"
  export GOMEMLIMIT=9GiB; v=$(sed -n '/golangci-lint-action/,/args:/s/^ *version: *v//p' .github/workflows/ci.yml); n="golangci-lint-$v-linux-amd64"
  if (cd $T && for f in "$n.tar.gz" "golangci-lint-$v-checksums.txt"; do curl -sSfLO --retry 5 "https://github.com/golangci/golangci-lint/releases/download/v$v/$f" || exit 1; done && grep " $n.tar.gz\$" "golangci-lint-$v-checksums.txt" | sha256sum -c - && tar xzf "$n.tar.gz") &&
     "$T/$n/golangci-lint" run --timeout=30m $ST/... $M/... > $T/lint.txt 2>&1; then result "linter $v" PASS; else result "linter $v" FAIL; tail -40 $T/lint.txt; fi ;;
2) complete indexer:1/2 ;;
3) complete indexer:2/2 ;;
4) complete mcp ;;
esac
step "end, code $bad"; exit $bad
