# -*- coding: utf-8 -*-
"""
生成【照片级】盲目标注素材 v2。

方法学要点
----------
2026-10-03 那版标注把「旧代码的预测」和「真值」放在同一张表里对照，
容易让标注者被代码输出锚定。本次刻意拆成两步：

  盲标阶段（本脚本产物）——只给**整帧原图，不画任何框、不告知检出数**。
    标注者独立数棋子、给每颗的 军衔/底色/字色。
  比对阶段——代码预测另存 code_pred.json，标注完成后才与真值 diff。

另外，truth_20261003.json 是**区域级**的（只针对 PieceDetector 检出的框），
无法回答"这帧本来有几颗棋子"，于是漏检无从度量。本次改为**照片级**，
并且【不预设棋子数量】——数量本身就是待标注的答案。

输出： junqi_refereeimages/_truth/label_v2/
    label_v2.txt      标注表（truth 留空，12 张已确认的预填）
    blind/sheet_XX.jpg 整帧缩略图，无任何标注
    code_pred.json    旧代码预测，标注完成后再用
"""
import io
import json
import os

from PIL import Image, ImageDraw, ImageFont

BASE = r"D:\junqi_referee\junqi_refereeimages"
TRUTH_DIR = os.path.join(BASE, "_truth")
OUT_DIR = os.path.join(TRUTH_DIR, "label_v2")
BLIND_DIR = os.path.join(OUT_DIR, "blind")

THUMB_W = 560
COLS, ROWS = 2, 2


def load(name):
    with io.open(os.path.join(TRUTH_DIR, name), encoding="utf-8") as f:
        return json.load(f)


def load_font(size):
    for name in ("msyh.ttc", "msyhbd.ttc", "simhei.ttf", "simsun.ttc"):
        p = os.path.join(r"C:\Windows\Fonts", name)
        if os.path.exists(p):
            try:
                return ImageFont.truetype(p, size)
            except Exception:
                pass
    return ImageFont.load_default()


def main():
    os.makedirs(BLIND_DIR, exist_ok=True)
    index = load("index.json")
    regions = load("regions.json")
    truth = load("truth_20261003.json")

    judged = {}
    for key in ("correct", "wrong"):
        for c in truth.get(key, []):
            bg, text = c["truth"].split("/")
            judged[c["idx"]] = {"bg": bg, "text": text, "rank": c.get("rank", "")}

    reg_by_key = {(r["photo"], r["regionIdx"]): r for r in regions}
    by_photo = {}
    for e in index:
        by_photo.setdefault(e["photo"], []).append(e)
    for k in by_photo:
        by_photo[k].sort(key=lambda e: e["ri"])

    photo_list = sorted(by_photo.keys())

    # ---------- code_pred.json（比对阶段才用） ----------
    code_pred = {}
    for photo, entries in by_photo.items():
        code_pred[photo] = [
            {
                "ri": e["ri"],
                "idx": e["idx"],
                "predBg": reg_by_key[(photo, e["ri"])]["predBg"],
                "predText": reg_by_key[(photo, e["ri"])]["predText"],
                "glare": reg_by_key[(photo, e["ri"])]["glare"],
                "alreadyConfirmed": e["idx"] in judged,
            }
            for e in entries
        ]
    with io.open(os.path.join(OUT_DIR, "code_pred.json"), "w", encoding="utf-8") as f:
        f.write(json.dumps(code_pred, ensure_ascii=False, indent=1))

    # ---------- label_v2.txt ----------
    L = []
    L.append("# 照片级盲目标注表 v2  (junqi_refereeimages, 51 张实拍照)")
    L.append("#")
    L.append("# 重要：表里的 truth 是空的，请独立判断，不要参考任何代码输出。")
    L.append("#       代码预测存在 code_pred.json，等你标完再比对。")
    L.append("#")
    L.append("# 怎么填（每张照片一行，只改 [ ] 内）：")
    L.append("#   1) 数一数画面里【真实有几颗棋子】，写进 pieces")
    L.append("#        1 / 2 / 3 ...；画面被手指或边角残片占据、看不清棋子 -> pieces 写 reject")
    L.append("#   2) 把每颗棋子的真值写进 truth，格式  军衔/底色/字色  ，多颗用 ; 分隔，顺序不限")
    L.append("#        例：排长/blue/white;排长/white/red")
    L.append("#        某一维看不清就写 ?（如 排长/?/white），**不要猜**")
    L.append("#   3) 标 [已确认] 的 12 张是 2026-10-03 你已确认过的，只需核对")
    L.append("#")
    L.append("# 看图： blind/sheet_00.jpg .. sheet_%02d.jpg（每张 4 帧，无任何标注）" % 0)
    L.append("")
    L.append("# id   photo                       pieces  truth")
    L.append("-" * 96)

    n_conf = 0
    for i, photo in enumerate(photo_list, start=1):
        entries = by_photo[photo]
        all_known = all(e["idx"] in judged for e in entries)
        if all_known and entries:
            cells = ["%s/%s/%s" % (judged[e["idx"]]["rank"] or "?",
                                  judged[e["idx"]]["bg"],
                                  judged[e["idx"]]["text"]) for e in entries]
            t = ";".join(cells) + "  [已确认]"
            n_conf += 1
        else:
            t = ""
        L.append("#%02d  %-27s  [%s]  [%s]"
                 % (i, photo, str(len(entries)) if all_known else "", t))

    with io.open(os.path.join(OUT_DIR, "label_v2.txt"), "w", encoding="utf-8") as f:
        f.write("\n".join(L) + "\n")

    # ---------- blind sheets：纯整帧，无标注 ----------
    font = load_font(20)
    thumb_h = int(THUMB_W * 1920 / 1440)
    cw, ch = THUMB_W + 16, thumb_h + 40
    sw, sh = cw * COLS, ch * ROWS
    per = COLS * ROWS

    n = 0
    for s in range(0, len(photo_list), per):
        chunk = photo_list[s:s + per]
        sheet = Image.new("RGB", (sw, sh), (245, 245, 245))
        d = ImageDraw.Draw(sheet)
        for k, photo in enumerate(chunk):
            cx, cy = (k % COLS) * cw, (k // COLS) * ch
            p = os.path.join(BASE, photo)
            if not os.path.exists(p):
                continue
            im = Image.open(p).convert("RGB")
            sc = THUMB_W / im.width
            im = im.resize((THUMB_W, int(im.height * sc)), Image.LANCZOS)
            idx_no = s + k + 1
            d.text((cx + 6, cy + 6), "#%02d" % idx_no, fill=(0, 0, 0), font=font)
            sheet.paste(im, (cx + 6, cy + 32))
        n += 1
        sheet.save(os.path.join(BLIND_DIR, "sheet_%02d.jpg" % (n - 1)), quality=88)

    print("photos=%d  regions=%d  confirmed=%d  sheets=%d"
          % (len(photo_list), len(index), n_conf, n))
    print("out=%s" % OUT_DIR)


if __name__ == "__main__":
    main()