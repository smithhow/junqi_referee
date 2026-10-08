# -*- coding: utf-8 -*-
"""解析 PCD| 行 -> 按真值配对 -> 逐色分桶 -> 拟合仿射漂移参数 -> 生成
lib/services/piece_drift_params.dart、tools/drift_table.json、tools/drift_summary.md。
用法：python tools/build_drift_table.py [--self-test]
"""
import sys, os, json, re, statistics, itertools

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
LOG = r"C:\Users\Administrator\junqi_phone_pull_20260904\replay\replay_drift.log"
TRUTH = os.path.join(ROOT, "junqi_refereeimages", "replay_truth_real.csv")
OUT_DART = os.path.join(ROOT, "lib", "services", "piece_drift_params.dart")
OUT_JSON = os.path.join(ROOT, "tools", "drift_table.json")
OUT_MD = os.path.join(ROOT, "tools", "drift_summary.md")

PRIOR = {  # 材料先验（D65）——build_drift_table 顶部按需调整
    'white': (245, 245, 245), 'yellow': (220, 190, 40), 'green': (0, 130, 70),
    'blue': (20, 60, 200), 'red': (190, 30, 30), 'black': (30, 30, 30),
}

# 每桶样本数 >= 此值才采信（plan §Task1 Step4）
MIN_SAMPLES = 5

# Rank.label（中文）-> 真值 CSV 里的英文枚举名
RANK_CN = {
    '司令': 'commander', '军长': 'general', '师长': 'divisionCommander',
    '旅长': 'brigadeCommander', '团长': 'regimentCommander',
    '营长': 'battalionCommander', '连长': 'companyCommander',
    '排长': 'platoonCommander', '工兵': 'engineer', '炸弹': 'bomb',
    '地雷': 'landmine', '军旗': 'flag',
}


def fit_linear(pts):
    """最小二乘 y = a*x + b。pts: list[(x, y)]；空返回 (0,0)。"""
    if not pts:
        return (0.0, 0.0)
    sx = sum(x for x, _ in pts); sy = sum(y for _, y in pts)
    sxx = sum(x * x for x, _ in pts); sxy = sum(x * y for x, y in pts)
    n = len(pts); den = n * sxx - sx * sx
    if abs(den) < 1e-12:
        return (0.0, sy / n)
    a = (n * sxy - sx * sy) / den
    return (a, (sy - a * sx) / n)


def rgb_to_hue(r, g, b):
    rd, gd, bd = r / 255.0, g / 255.0, b / 255.0
    mx = max(rd, gd, bd); mn = min(rd, gd, bd)
    d = mx - mn
    if d == 0:
        return 0.0
    if mx == rd:
        h = 60 * (((gd - bd) / d) % 6)
    elif mx == gd:
        h = 60 * (((bd - rd) / d) + 2)
    else:
        h = 60 * (((rd - gd) / d) + 4)
    return h % 360.0


def hue_dist(a, b):
    d = abs(a - b) % 360.0
    return 360.0 - d if d > 180.0 else d


def median_rgb(samples):
    r = statistics.median(s[0] for s in samples)
    g = statistics.median(s[1] for s in samples)
    b = statistics.median(s[2] for s in samples)
    return (r, g, b)


def to_rank_en(x):
    if x in RANK_CN:
        return RANK_CN[x]
    if x in RANK_CN.values():
        return x
    return None


_ANSI = re.compile(r'\x1b\[[0-9;]*[A-Za-z]')
_PCD = re.compile(
    r'PCD\|([^|\r\n]+)\|rank=([^|]+)\|ring=(\d+),(\d+),(\d+)\|'
    r'core=(\d+),(\d+),(\d+)\|nRing=(\d+)\|nCore=(\d+)')


def parse_pcd(log_path):
    """返回 {image: [entry, ...]}。PCD 段可能被 reporter 输出同行交错，整段正则抽取。"""
    if not os.path.exists(log_path):
        return {}
    with open(log_path, 'rb') as f:
        raw = f.read()
    text = raw.decode('utf-8', errors='replace')
    text = _ANSI.sub('', text)
    out = {}
    for m in _PCD.finditer(text):
        name = m.group(1).strip()
        out.setdefault(name, []).append({
            'rank_cn': m.group(2).strip(),
            'rank_en': to_rank_en(m.group(2).strip()),
            'ring': (int(m.group(3)), int(m.group(4)), int(m.group(5))),
            'core': (int(m.group(6)), int(m.group(7)), int(m.group(8))),
            'nring': int(m.group(9)),
            'ncore': int(m.group(10)),
        })
    return out


def parse_truth(truth_path):
    """返回 {image: [{'rank','bg','txt'}, ...]}。"""
    rows = {}
    with open(truth_path, encoding='utf-8-sig') as f:
        header = f.readline()
        for line in f:
            line = line.strip()
            if not line:
                continue
            image, expected = line.split(',', 1)
            entries = []
            for part in expected.split(';'):
                rank, bg, txt = part.split('/')
                entries.append({'rank': rank, 'bg': bg, 'txt': txt})
            rows[image] = entries
    return rows


def best_assignment(pcd_entries, truth_entries):
    """把同一张照片的 probe 条目按 rank（并列时用 ring 主色相）配到真值条目。

    返回 [(pcd_entry, truth_entry), ...]，无法完全配对返回 None。
    """
    n, m = len(pcd_entries), len(truth_entries)
    if n != m or n == 0 or n > 6:
        return None
    best, best_cost = None, None
    for perm in itertools.permutations(range(m)):
        cost, ok = 0.0, True
        for i, tj in enumerate(perm):
            pe, t = pcd_entries[i], truth_entries[tj]
            if pe['rank_en'] is None or pe['rank_en'] != t['rank']:
                ok = False
                break
            ph = rgb_to_hue(*pe['ring'])
            th = rgb_to_hue(*PRIOR[t['bg']])
            cost += hue_dist(ph, th)
        if ok and (best_cost is None or cost < best_cost):
            best_cost, best = cost, perm
    if best is None:
        return None
    return [(pcd_entries[i], truth_entries[best[i]]) for i in range(n)]


def collect(pcd, truth):
    """逐张配对 -> 采样。返回 (buckets, paired_count, skipped_count, total_pcd_photos)。"""
    buckets = {}  # (part, color) -> [ (r,g,b), ... ]
    paired = skipped = 0
    for name in sorted(set(pcd) | set(truth)):
        p, t = pcd.get(name), truth.get(name)
        if not p or not t:
            if p:
                skipped += 1
            continue
        assign = best_assignment(p, t)
        if assign is None:
            skipped += 1
            continue
        paired += 1
        for pe, te in assign:
            if pe['nring'] >= 20:
                buckets.setdefault(('bg', te['bg']), []).append(pe['ring'])
            if pe['ncore'] >= 10 and pe['core'] != (0, 0, 0):
                buckets.setdefault(('txt', te['txt']), []).append(pe['core'])
    return buckets, paired, skipped, len(pcd)


def bucket_stats(samples):
    med = median_rgb(samples)
    r, g, b = med
    hues = [rgb_to_hue(*s) for s in samples]
    vals = [(s[0] + s[1] + s[2]) / 3.0 for s in samples]
    over = sum(1 for s in samples if max(s) >= 250)
    warm = sum(1 for s in samples if s[0] > s[1])
    return {
        'n': len(samples),
        'rgb': [round(r, 1), round(g, 1), round(b, 1)],
        'rg': round(r / g, 3) if g else None,
        'gb': round(g / b, 3) if b else None,
        'bg_ratio': round(b / g, 3) if g else None,
        'hue_median': round(statistics.median(hues), 1),
        'value_median': round(statistics.median(vals), 1),
        'overexposed_share': round(over / len(samples), 3),
        'warm_share': round(warm / len(samples), 3),
    }


def build():
    pcd = parse_pcd(LOG)
    truth = parse_truth(TRUTH)
    buckets, paired, skipped, total_pcd = collect(pcd, truth)

    stats = {}
    for key, samples in buckets.items():
        if len(samples) >= MIN_SAMPLES:
            stats[key] = bucket_stats(samples)

    # 各色类通道中位（合并 bg/txt，每色类一个点）
    color_samples = {}
    for (part, color), samples in buckets.items():
        color_samples.setdefault(color, []).extend(samples)
    color_med = {}
    for color, samples in color_samples.items():
        if len(samples) >= MIN_SAMPLES:
            color_med[color] = median_rgb(samples)

    pts = {'r': [], 'g': [], 'b': []}
    for color, med in color_med.items():
        pts['r'].append((PRIOR[color][0], med[0]))
        pts['g'].append((PRIOR[color][1], med[1]))
        pts['b'].append((PRIOR[color][2], med[2]))

    (ar, br) = fit_linear(sorted(pts['r']))
    (ag, bg) = fit_linear(sorted(pts['g']))
    (ab, bb) = fit_linear(sorted(pts['b']))

    # "白→黄 / 绿→蓝"判读：夹断（过曝占比高）还是暖移（同亮度 R/G>1）
    def verdict():
        wbg = stats.get(('bg', 'white'))
        wtxt = stats.get(('txt', 'white'))
        gbg = stats.get(('bg', 'green'))
        over_shares = [v['overexposed_share'] for v in stats.values()]
        warm_shares = [v['warm_share'] for v in stats.values()]
        lines = []
        if wbg:
            lines.append(
                "白底: n=%d RGB=%s R/G=%s 过曝占比=%.2f 暖占比(R>G)=%.2f"
                % (wbg['n'], wbg['rgb'], wbg['rg'], wbg['overexposed_share'], wbg['warm_share']))
        if wtxt:
            lines.append(
                "白字: n=%d RGB=%s R/G=%s 过曝占比=%.2f 暖占比=%.2f"
                % (wtxt['n'], wtxt['rgb'], wtxt['rg'], wtxt['overexposed_share'], wtxt['warm_share']))
        if gbg:
            lines.append(
                "绿底: n=%d RGB=%s G/B=%s 过曝占比=%.2f"
                % (gbg['n'], gbg['rgb'], gbg['gb'], gbg['overexposed_share']))
        max_over = max(over_shares) if over_shares else 0.0
        if max_over >= 0.5:
            call = "夹断为主（某色类过曝/夹断占比高）"
        elif warm_shares and max(warm_shares) >= 0.65:
            call = "暖移为主（R>G 占比高，通道未大量夹断）"
        else:
            call = "暖移/夹断均不显著（可能受样本量或光照限制）"
        return lines, call, max_over

    vlines, vcall, vmaxover = verdict()

    # ---- 写 Dart 参数 ----
    dart = (
        "// 生成自 tools/build_drift_table.py，勿手改。见 "
        "docs/superpowers/specs/2026-10-08-piece-color-generalization-design.md\n"
        "import 'piece_drift.dart';\n\n"
        "const kDriftParams = DriftParams(\n"
        "  ar: %.6f, br: %.6f, ag: %.6f, bg: %.6f, ab: %.6f, bb: %.6f,\n"
        ");\n" % (ar, br, ag, bg, ab, bb)
    )
    with open(OUT_DART, 'w', encoding='utf-8') as f:
        f.write(dart)

    # ---- 写 JSON ----
    data = {
        'params': {'ar': ar, 'br': br, 'ag': ag, 'bg': bg, 'ab': ab, 'bb': bb},
        'prior': {k: list(v) for k, v in PRIOR.items()},
        'min_samples': MIN_SAMPLES,
        'photos': {'paired': paired, 'skipped': skipped, 'pcd_photos': total_pcd},
        'buckets': [
            dict(part=k[0], color=k[1], **v) for k, v in sorted(stats.items())
        ],
        'color_class_medians': {k: [round(x, 1) for x in v] for k, v in color_med.items()},
        'fit_points': pts,
        'verdict': {'call': vcall, 'max_overexposed_share': vmaxover, 'notes': vlines},
    }
    with open(OUT_JSON, 'w', encoding='utf-8') as f:
        json.dump(data, f, ensure_ascii=False, indent=2)

    # ---- 写 Markdown 摘要 ----
    md = []
    md.append("# 颜色漂移测量摘要（tools/build_drift_table.py 生成）\n")
    md.append("## 拟合仿射参数（cap = a·true + b）\n")
    md.append("```dart")
    md.append("const kDriftParams = DriftParams(")
    md.append("  ar: %.6f, br: %.6f, ag: %.6f, bg: %.6f, ab: %.6f, bb: %.6f,"
              % (ar, br, ag, bg, ab, bb))
    md.append(");")
    md.append("```\n")
    md.append("照片配对：paired=%d / skipped=%d（PCD 照片 %d；真值 51 张）\n"
              % (paired, skipped, total_pcd))
    md.append("## 逐色分桶（样本数 >= %d 才采信）\n" % MIN_SAMPLES)
    md.append("| part | color | n | RGB中位 | R/G | B/G | 色相中位 | 亮度中位 | 过曝占比 | R>G占比 |")
    md.append("|------|-------|---|---------|-----|-----|----------|----------|----------|---------|")
    for k, v in sorted(stats.items()):
        md.append("| %s | %s | %d | %s | %s | %s | %s | %s | %.2f | %.2f |"
                  % (k[0], k[1], v['n'], v['rgb'], v['rg'], v['bg_ratio'],
                     v['hue_median'], v['value_median'],
                     v['overexposed_share'], v['warm_share']))
    md.append("")
    md.append("## 各色类通道中位（拟合输入点）\n")
    md.append("| color | 真实先验 | 拍摄中位 |")
    md.append("|-------|----------|----------|")
    for color in sorted(color_med):
        md.append("| %s | %s | %s |" % (color, PRIOR[color], tuple(round(x, 1) for x in color_med[color])))
    md.append("")
    md.append("## 判读：白→黄 / 绿→蓝 是夹断还是暖移\n")
    for ln in vlines:
        md.append("- " + ln)
    md.append("")
    md.append("**结论：%s**（最大过曝占比=%.2f）\n" % (vcall, vmaxover))
    with open(OUT_MD, 'w', encoding='utf-8') as f:
        f.write("\n".join(md))

    # ---- 控制台 ----
    print("photos: paired=%d skipped=%d pcd_photos=%d" % (paired, skipped, total_pcd))
    print("kDriftParams: ar=%.6f br=%.6f ag=%.6f bg=%.6f ab=%.6f bb=%.6f"
          % (ar, br, ag, bg, ab, bb))
    print("verdict:", vcall)
    for ln in vlines:
        print("  " + ln)
    print("wrote:", OUT_DART)
    print("wrote:", OUT_JSON)
    print("wrote:", OUT_MD)


def _self_test():
    for (a, b, pts) in [
        (0.6, 120.0, [(20, 0.6*20+120), (60, 0.6*60+120), (100, 0.6*100+120),
                      (140, 0.6*140+120), (180, 0.6*180+120)]),
        (0.5, 100.0, [(30, 0.5*30+100), (70, 0.5*70+100), (150, 0.5*150+100)]),
    ]:
        fa, fb = fit_linear(pts)
        assert abs(fa - a) < 1e-9 and abs(fb - b) < 1e-9, (fa, fb)
    assert fit_linear([]) == (0.0, 0.0)
    # 配对：rank 唯一 + 并列用色相
    pe = [
        {'rank_cn': '排长', 'rank_en': 'platoonCommander', 'ring': (30, 70, 200), 'core': (245, 245, 245), 'nring': 100, 'ncore': 50},
        {'rank_cn': '排长', 'rank_en': 'platoonCommander', 'ring': (245, 245, 245), 'core': (30, 70, 200), 'nring': 100, 'ncore': 50},
    ]
    te = [
        {'rank': 'platoonCommander', 'bg': 'blue', 'txt': 'white'},
        {'rank': 'platoonCommander', 'bg': 'white', 'txt': 'blue'},
    ]
    a = best_assignment(pe, te)
    assert a is not None and a[0][1]['bg'] == 'blue' and a[1][1]['bg'] == 'white', a
    bad = [dict(e, rank_en='commander') for e in pe]
    assert best_assignment(bad, te) is None
    print("self-test OK")


if __name__ == '__main__':
    if '--self-test' in sys.argv:
        _self_test()
    else:
        build()
