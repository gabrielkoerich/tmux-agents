import glob, re

def replace_here_strings(line):
    while '<<<' in line:
        idx = line.index('<<<')
        # Extract the RHS argument after <<< (e.g. "$var" or "$(...)")
        rhs_part = line[idx+3:].lstrip()
        if rhs_part.startswith('"'):
            # Walk matching double quotes (handling nested $(...))
            depth = 0
            end = 1
            while end < len(rhs_part):
                ch = rhs_part[end]
                if ch == '\\':
                    end += 2
                    continue
                if rhs_part[end:end+2] == '$(':
                    depth += 1
                    end += 2
                    continue
                if ch == ')' and depth > 0:
                    depth -= 1
                elif ch == '"' and depth == 0:
                    end += 1
                    break
                end += 1
            rhs = rhs_part[:end]
            after = rhs_part[end:]
        else:
            m = re.match(r'(\S+)(.*)', rhs_part)
            rhs, after = m.group(1), m.group(2)

        # Walk backward from idx to find the start of the simple command
        prefix = line[:idx].rstrip()
        sq = dq = paren = 0
        start = 0
        for i in range(len(prefix) - 1, -1, -1):
            ch = prefix[i]
            if ch == "'" and dq == 0:
                sq ^= 1
            elif ch == '"' and sq == 0:
                dq ^= 1
            elif sq == 0 and dq == 0:
                if ch == ')':
                    paren += 1
                elif ch == '(':
                    if paren > 0:
                        paren -= 1
                    else:
                        start = i + 1
                        break
                elif paren == 0 and ch in ';|{':
                    start = i + 1
                    break
                elif paren == 0 and prefix[i:i+3] == 'if ':
                    start = i + 3
                    break

        lead = prefix[:start]
        if lead and not lead.endswith((' ', '\t', '(', '{', ';', '|')):
            lead += ' '
        cmd = prefix[start:].strip()
        line = f"{lead}printf '%s\\n' {rhs} | {cmd}{after}"
    return line

for path in glob.glob("./scripts/*"):
    if path.endswith(".bak"):
        continue
    with open(path, "r") as f:
        lines = f.readlines()
    new_lines = [replace_here_strings(l) for l in lines]
    if new_lines != lines:
        with open(path, "w") as f:
            f.writelines(new_lines)
        print("Cleaned:", path)

# Fix hermes jq
path = "./scripts/agents"
with open(path, "r") as f:
    src = f.read()

find = """$(jq -r '(.gateway_state // "" | tostring), (.active_agents // 0 | tostring), (.active_work // "" | tostring),
printf '%s\\n' "$raw" | ([(.platforms // {}) | to_entries[] | select(.value.needs_attention == true) | .key] | join(","))' 2>/dev/null)"""

rep = """$(printf '%s\\n' "$raw" | jq -r '(.gateway_state // "" | tostring), (.active_agents // 0 | tostring), (.active_work // "" | tostring),
      ([(.platforms // {}) | to_entries[] | select(.value.needs_attention == true) | .key] | join(","))' 2>/dev/null)"""

assert find in src, "Pattern not found"

with open(path, "w") as f:
    f.write(src.replace(find, rep, 1))

print("Fixed: hermes_state")
