#!/usr/bin/env python3
"""校验 .agents/skills/ 的结构完整性与路径引用。

skill 最常见的腐化方式是文档改名、文件移动后留下断链，以及 frontmatter 与目录名不一致
（不一致时 Agent 可能按 name 加载失败）。改完 skill 跑一次即可。

用法（仓库根或任意目录均可）：
    python .agents/skills/check_skills.py
    python .agents/skills/check_skills.py -v      # 连带打印每个 skill 的行数

退出码：0 全部通过，1 有问题。
"""
import os
import re
import sys

VERBOSE = '-v' in sys.argv

SK = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(SK, '..', '..'))
FLUTTER = os.path.join(ROOT, 'legado-flutter')


def resolve(part, base):
    """按仓库根 / legado-flutter/ 两处依次尝试。"""
    for pref in (ROOT, FLUTTER):
        if os.path.exists(os.path.join(pref, part)):
            return True
    return False


def main():
    errs = []
    skills = sorted(d for d in os.listdir(SK) if os.path.isdir(os.path.join(SK, d)))

    for name in skills:
        path = os.path.join(SK, name, 'SKILL.md')
        if not os.path.exists(path):
            errs.append(f'{name}: 缺 SKILL.md')
            continue

        text = open(path, encoding='utf-8').read()
        if not text.startswith('---\n'):
            errs.append(f'{name}: 缺 frontmatter')
            continue

        fm, sep, body = text[4:].partition('\n---\n')
        if not sep:
            errs.append(f'{name}: frontmatter 未闭合')
            continue

        m = re.search(r'^name:\s*(\S+)\s*$', fm, re.M)
        d = re.search(r'^description:\s*(.+)$', fm, re.M)
        if not m:
            errs.append(f'{name}: frontmatter 缺 name')
        elif m.group(1) != name:
            errs.append(f'{name}: name={m.group(1)} 与目录名不一致')
        if not d or len(d.group(1)) < 20:
            errs.append(f'{name}: description 缺失或过短')

        for link in re.findall(r'\]\(([^)#]+)\)', body):
            if link.startswith(('http://', 'https://')):
                continue
            t = os.path.normpath(os.path.join(os.path.dirname(path), link))
            if not os.path.exists(t):
                errs.append(f'{name}: 断链 {link}')

        for tok in re.findall(r'`([^`]+)`', body):
            for part in re.findall(
                r'(?:docs|legado-flutter|sources|packages|scripts|app)/[\w\-./]+', tok
            ):
                part = part.rstrip('.,;:)）')
                if 'xxx' in part or '<' in part:
                    continue
                if not resolve(part, path):
                    errs.append(f'{name}: 路径不存在 {part}')

        if VERBOSE:
            print(f'  {name:28} {len(text.splitlines()):4} 行')

    idx = os.path.join(SK, 'README.md')
    if os.path.exists(idx):
        body = open(idx, encoding='utf-8').read()
        for link in re.findall(r'\]\(([^)#]+)\)', body):
            if link.startswith(('http://', 'https://')):
                continue
            if not os.path.exists(os.path.normpath(os.path.join(SK, link))):
                errs.append(f'README: 断链 {link}')
    else:
        errs.append('缺 README.md')

    ag = open(os.path.join(ROOT, 'AGENTS.md'), encoding='utf-8').read()
    for name in skills:
        if f'`{name}`' not in ag:
            errs.append(f'AGENTS.md 未提及 {name}')

    print(f'skills: {len(skills)}')
    if errs:
        print('\n'.join(errs))
        return 1
    print('OK: 全部通过')
    return 0


if __name__ == '__main__':
    sys.exit(main())
