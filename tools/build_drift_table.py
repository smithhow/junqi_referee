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


A_FLOOR = 0.05  # 物理约束 a>0：LS 给出 a<=0 时的正向下限
IDENT_MIN = 20.0  # 可辨识性门：某通道拍摄动态范围 < 此值则无法辨识斜率
SLOPE_RATIO = 2.0  # 斜率一致性门：max(a_c)/min(a_c) > 此值 ⇒ 逐通道斜率不可辨识

BANDS = {
    'white': 'v>0.70 & s<0.25',
    'yellow': '15<=h<80',
    'green': '80<=h<190',
    'blue': '190<=h<270',
    'red': 'h>=320 or h<15',
}


def rgb_to_hsv(r, g, b):
    """返回 (h 0-360, s 0-1, v 0-1)。"""
    rd, gd, bd = r / 255.0, g / 255.0, b / 255.0
    mx, mn = max(rd, gd, bd), min(rd, gd, bd)
    d = mx - mn
    if d == 0:
        h = 0.0
    elif mx == rd:
        h = 60 * (((gd - bd) / d) % 6)
    elif mx == gd:
        h = 60 * (((bd - rd) / d) + 2)
    else:
        h = 60 * (((rd - gd) / d) + 4)
    s = 0.0 if mx == 0 else d / mx
    return h % 360.0, s, mx


def in_band(color, h, s, v):
    if color == 'white':
        return v > 0.70 and s < 0.25
    if color == 'red':
        return h >= 320.0 or h < 15.0
    lo, hi = {'yellow': (15, 80), 'green': (80, 190), 'blue': (190, 270)}[color]
    return lo <= h < hi


def fit_linear_constrained(pts):
    """LS y=a*x+b，物理约束 a>0、b>=0（闪光对每通道单调增）。

    若 LS 给出 a<=0，则把 a 夹到正向下限并据此重估 b，并在 notes 记录。
    返回 {a,b,notes,residuals(pred-cap),rmse,max_abs}。
    """
    a, b = fit_linear(pts)
    notes = []
    if a <= 0:
        a = A_FLOOR
        notes.append('a<=0 -> clamp a=%.3f, refit b' % A_FLOOR)
        b = sum(y - a * x for x, y in pts) / len(pts)
    if b < 0:
        b = 0.0
        notes.append('b<0 -> clamp 0')
    res = [(a * x + b) - y for x, y in pts]
    rmse = (sum(r * r for r in res) / len(res)) ** 0.5
    return {'a': a, 'b': b, 'notes': notes,
            'residuals': [round(r, 2) for r in res],
            'rmse': round(rmse, 2),
            'max_abs': round(max(abs(r) for r in res), 2)}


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

    # 拟合只用 bg（ring）样本：文字桶被冲淡成近灰，会病态化拟合。
    # 每色类一个点（该色类 bg 桶的通道中位）。
    bg_med = {}
    for (part, color), samples in buckets.items():
        if part == 'bg' and len(samples) >= MIN_SAMPLES:
            bg_med[color] = median_rgb(samples)
    # 全量色类中位（含 txt，仅用于报告表）
    color_samples = {}
    for (part, color), samples in buckets.items():
        color_samples.setdefault(color, []).extend(samples)
    color_med = {c: median_rgb(s) for c, s in color_samples.items() if len(s) >= MIN_SAMPLES}

    pts = {'r': [], 'g': [], 'b': []}
    for color, med in bg_med.items():
        pts['r'].append((PRIOR[color][0], med[0]))
        pts['g'].append((PRIOR[color][1], med[1]))
        pts['b'].append((PRIOR[color][2], med[2]))

    # 先按控制器要求做"逐通道独立"拟合（bg only，约束 a>0, b>=0）
    fr = fit_linear_constrained(sorted(pts['r']))
    fg = fit_linear_constrained(sorted(pts['g']))
    fb = fit_linear_constrained(sorted(pts['b']))
    fits = {'r': fr, 'g': fg, 'b': fb}
    for ch in 'rgb':
        ys = [y for _, y in pts[ch]]
        fits[ch]['range'] = round((max(ys) - min(ys)) if ys else 0.0, 1)
        fits[ch]['identifiable'] = fits[ch]['range'] >= IDENT_MIN

    # 可辨识性/一致性门：
    #  (a) 某通道拍摄动态范围 < IDENT_MIN ⇒ 该通道斜率无法辨识；
    #  (b) 逐通道斜率彼此相差过大（max/min > SLOPE_RATIO）⇒ 独立斜率是过参数化，
    #      逆变换会把某通道过度放大（实测 a_b/a_g≈4.2 时 green→blue）。
    # 两种情况下都退化到物理的"均匀加白 + 白平衡偏置"模型：共享斜率 a + 逐通道截距 b_c。
    slopes = [fits[ch]['a'] for ch in 'rgb']
    ratio = (max(slopes) / min(slopes)) if min(slopes) > 0 else 1e9
    range_ok = all(fits[ch]['identifiable'] for ch in 'rgb')
    model = 'per-channel'
    if not (range_ok and ratio <= SLOPE_RATIO):
        model = 'shared-slope(additive-white)'
        best_a, best_rss = None, None
        for k in range(1, 401):  # a ∈ (0,2]，步长 0.005
            a = k * 0.005
            rss = 0.0
            for ch in 'rgb':
                bc = sum(y - a * x for x, y in pts[ch]) / len(pts[ch])
                if bc < 0:
                    bc = 0.0
                rss += sum((a * x + bc - y) ** 2 for x, y in pts[ch])
            if best_rss is None or rss < best_rss:
                best_rss, best_a = rss, a
        shared_a = best_a
        for i, ch in enumerate('rgb'):
            f = fits[ch]
            bc = sum(y - shared_a * x for x, y in pts[ch]) / len(pts[ch])
            f['a'] = shared_a
            f['b'] = bc if bc > 0 else 0.0
            f['notes'] = f['notes'] + [
                'shared-slope model (per-channel slope=%.4f rejected; range=%.1f, slope-ratio=%.2f)'
                % (slopes[i], f['range'], ratio)]
            res = [(f['a'] * x + f['b']) - y for x, y in pts[ch]]
            f['residuals'] = [round(r, 2) for r in res]
            f['rmse'] = round((sum(r * r for r in res) / len(res)) ** 0.5, 2)
            f['max_abs'] = round(max(abs(r) for r in res), 2)

    ar, br = fr['a'], fr['b']
    ag, bg = fg['a'], fg['b']
    ab, bb = fb['a'], fb['b']

    # 逐色类验证：bg 拍摄中位 -> 反漂移 (cap-b)/a -> clamp -> HSV -> 色带
    valid = []
    coef = {'r': (ar, br), 'g': (ag, bg), 'b': (ab, bb)}
    for color in sorted(bg_med):
        cap = bg_med[color]
        back = []
        for i, ch in enumerate('rgb'):
            a_c, b_c = coef[ch]
            back.append(min(255.0, max(0.0, (cap[i] - b_c) / a_c)))
        h, s, v = rgb_to_hsv(*back)
        valid.append({'color': color,
                      'captured': [round(x, 1) for x in cap],
                      'derived': [round(x, 1) for x in back],
                      'h': round(h, 1), 's': round(s, 3), 'v': round(v, 3),
                      'band': BANDS[color], 'ok': in_band(color, h, s, v)})
    all_ok = all(x['ok'] for x in valid)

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
        'bg_class_medians': {k: [round(x, 1) for x in v] for k, v in bg_med.items()},
        'fit_points': pts,
        'fit': {'r': fr, 'g': fg, 'b': fb},
        'model': model,
        'slope_ratio': round(ratio, 3),
        'validation': valid,
        'validation_all_ok': all_ok,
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
    md.append("## 拟合输入：bg（环带）色类通道中位\n")
    md.append("| color | 真实先验 | 拍摄中位(bg) |")
    md.append("|-------|----------|--------------|")
    for color in sorted(bg_med):
        md.append("| %s | %s | %s |" % (color, PRIOR[color], tuple(round(x, 1) for x in bg_med[color])))
    md.append("")
    md.append("## 拟合参数与残差（物理约束 a>0, b>=0）\n")
    md.append("**模型：%s**（斜率一致性门 max/min≤%.1f；range 门≥%.0f）\n"
              % (model, SLOPE_RATIO, IDENT_MIN))
    md.append("| 通道 | a | b | 拍摄动态范围 | 可辨识 | RMSE | max|残差| | 约束说明 |")
    md.append("|------|---|---|--------------|--------|------|-----------|----------|")
    for ch, f in (('r', fr), ('g', fg), ('b', fb)):
        md.append("| %s | %.6f | %.6f | %.1f | %s | %.2f | %.2f | %s |"
                  % (ch, f['a'], f['b'], f['range'],
                     'yes' if f['identifiable'] else '**NO**', f['rmse'], f['max_abs'],
                     ('; '.join(f['notes']) if f['notes'] else '未触发约束')))
    if model != 'per-channel':
        md.append("")
        md.append("> 逐通道独立斜率不可辨识（拍摄动态范围过小，或通道间斜率差 > %.1f 倍，"
                  "逆变换会过度放大某通道）；已采用物理的**均匀加白**模型："
                  "共享斜率 a + 逐通道截距 b_c。\n" % SLOPE_RATIO)
    md.append("")
    md.append("残差（预测−实测，逐色类）：r=%s g=%s b=%s\n"
              % (fr['residuals'], fg['residuals'], fb['residuals']))
    md.append("## 逐色类反漂移验证\n")
    md.append("拍摄中位 -> `(cap-b)/a` -> clamp[0,255] -> HSV -> 期望色带。\n")
    md.append("| color | 拍摄中位 | 反漂移后 | h | s | v | 期望色带 | 通过 |")
    md.append("|-------|----------|----------|---|---|---|----------|------|")
    for v in valid:
        md.append("| %s | %s | %s | %s | %s | %s | %s | %s |"
                  % (v['color'], v['captured'], v['derived'], v['h'], v['s'], v['v'],
                     v['band'], 'OK' if v['ok'] else 'FAIL'))
    md.append("")
    md.append("**反漂移验证：%s**\n" % ('全部落带' if all_ok else '存在落带失败（见上表）'))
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
    print("model:", model, "slope_ratio=%.2f" % ratio)
    print("verdict:", vcall)
    for ln in vlines:
        print("  " + ln)
    for ch, f in (('r', fr), ('g', fg), ('b', fb)):
        print("fit %s: a=%.6f b=%.6f range=%.1f identifiable=%s rmse=%.2f max|res|=%.2f notes=%s"
              % (ch, f['a'], f['b'], f['range'], f['identifiable'],
                 f['rmse'], f['max_abs'], f['notes']))
    for v in valid:
        print("valid %s: cap=%s -> %s h=%.1f s=%.3f v=%.3f band=[%s] %s"
              % (v['color'], v['captured'], v['derived'], v['h'], v['s'], v['v'],
                 v['band'], 'OK' if v['ok'] else 'FAIL'))
    print("validation_all_ok:", all_ok)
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
    # 约束拟合：正相关保持；负相关被夹到正下限并记录
    f = fit_linear_constrained([(0, 100), (128, 140), (255, 180)])
    assert f['a'] > 0 and f['b'] >= 0 and not f['notes'], f
    f2 = fit_linear_constrained([(0, 200), (255, 100)])
    assert f2['a'] > 0 and f2['notes'], f2
    # 色带
    assert in_band('white', 0, 0.1, 0.9)
    assert in_band('green', 120, 0.5, 0.6) and not in_band('green', 200, 0.5, 0.6)
    assert in_band('red', 350, 0.6, 0.6) and in_band('blue', 220, 0.6, 0.6)
    print("self-test OK")


if __name__ == '__main__':
    if '--self-test' in sys.argv:
        _self_test()
    else:
        build()
