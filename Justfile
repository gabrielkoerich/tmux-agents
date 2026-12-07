fix:
  python3 bash-fixer.py
  @sed -i '' 's/{printf/{ printf/g' ./scripts/sidebar
  @bash -n ./scripts/sidebar && echo "OK: sidebar"

check:
  #!/usr/bin/env bash
  # Check syntax of all scripts (no output = valid)
  for f in ./scripts/*; do
    [[ "$f" == *.bak ]] && continue
    bash -n "$f" && echo "OK: $f"
  done

  # Check if any <<< or < <( constructs are left
  grep -rn '<<<\|< <(' ./scripts/ --exclude='*.bak'

  echo 0

test:
  bats tests
