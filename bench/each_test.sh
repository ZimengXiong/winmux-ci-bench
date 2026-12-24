set -u
source ./script/setup.sh
swift build --build-tests --disable-index-store 2>&1 | tail -40 || true
rm -f results.txt
for class in ConfigWatcherTest LayoutStateTest ConfigEditStateTest; do
  for name in $(grep -ho 'func test[A-Za-z0-9]*' $(grep -rl "class $class" Sources/AppBundleTests) | awk '{print $2}'); do
    log="$class-$name.log"
    if swift test --skip-build --disable-index-store --filter "$class/$name" > "$log" 2>&1; then
      result=pass
    elif grep -q "unexpected signal\|Fatal error\|exited with" "$log"; then
      result=CRASH
    else
      result=fail
    fi
    echo "RESULT $result $class/$name" | tee -a results.txt
    if [ "$result" != pass ]; then grep -E "error:|Fatal error|signal|die|must contain|Illegal" "$log" | cut -c1-400 | head -4; fi
  done
done
sort results.txt | awk '{print $2}' | uniq -c
test -s results.txt
