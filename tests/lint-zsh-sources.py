"""Check recurrent zsh source mistakes that a syntax check accepts."""
import re
import sys
from pathlib import Path


def check(source):
    loops = []
    temporary_files = set()
    for number, line in enumerate(source.read_text().splitlines(), 1):
        code = line.strip()
        if not code or code.startswith("#"):
            continue
        indent = len(line) - len(line.lstrip())
        while loops and indent <= loops[-1]:
            loops.pop()
        if re.match(r"(for|while|until)\s", code):
            loops.append(indent)
        for match in re.finditer(r'\b(\w+)=\"?\$\(mktemp(?:\s|\))', code):
            temporary_files.add(match[1])
        if re.search(r'\$[A-Za-z_]\w*:refs/', code):
            yield number, "brace variable before a refspec colon"
        if loops and re.match(r"local\s+(\w+);\s*\1=", code):
            yield number, "declare the variable before the loop"
        redirect = re.search(r'(?<![>])>\s*"\$(\w+)"', code)
        if redirect and redirect[1] in temporary_files:
            yield number, "use >| to rewrite a mktemp file under noclobber"
        if code == "}" and indent == 0:
            temporary_files.clear()


failed = False
for source in sorted(Path(sys.argv[1]).rglob("*.sh")):
    for number, message in check(source):
        print(f"{source}:{number}: {message}")
        failed = True
sys.exit(int(failed))
