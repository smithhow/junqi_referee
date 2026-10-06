# -*- coding: utf-8 -*-
"""
把 51 张实拍照的目视读数落成两份文件：

  label_v2_proposal.txt      —— 给你核对/修改的标注表（预填了我的读数）
  replay_truth_real.csv      —— replay_verify.ps1 可直接吃的真值表

【重要】这是**机器（我）目视读出的提案，不是真值**。
        我已经出现过把"黄底绿字"读成"黄底白字"的错误（反光把绿字冲淡）。
        请核对 label_v2_proposal.txt，改完我再据此重生成 CSV。

底色 -> 棋子类型（依据用户 2026-10-04 确认：测试用 4 种配色，且无黄底白字）
    blue   -> 排长/blue/white
    yellow -> 排长/yellow/green
    white  -> 排长/white/red
    green  -> 排长/green/yellow
注意：这 4 种只是该用户的测试棋子，**不是通用配色规范**，
      不得作为先验写进识别代码。
"""
import io
import os
import re

BASE = r"D:\junqi_referee\junqi_refereeimages"
L2 = os.path.join(BASE, "_truth", "label_v2")

BG2TYPE = {
    "blue":   "platoonCommander/blue/white",
    "yellow": "platoonCommander/yellow/green",
    "white":  "platoonCommander/white/red",
    "green":  "platoonCommander/green/yellow",
}

# 我的目视读数（底色，无序）—— 按 blind/sheet_XX.jpg 逐帧读出
READ = {
    1: "blue,yellow",   2: "blue,yellow",   3: "blue,white",    4: "yellow,green",
    5: "white,blue",    6: "yellow,blue",   7: "white,blue",    8: "yellow,blue",
    9: "white,blue",   10: "white,blue",   11: "white,blue",   12: "yellow,green",
   13: "white,blue",   14: "green,yellow", 15: "yellow,blue",  16: "green,white",
   17: "yellow,blue", 18: "green,yellow", 19: "yellow,green", 20: "green,white",
   21: "white,blue",   22: "green,yellow", 23: "white,blue",   24: "white,blue",
   25: "yellow,green",26: "white,green",  27: "yellow,green", 28: "yellow,blue",
   29: "yellow,blue", 30: "yellow,blue",  31: "white,blue",   32: "white,green",
   33: "blue,yellow", 34: "white,green",  35: "white,green",  36: "white,blue",
   37: "yellow,green",38: "yellow,green", 39: "yellow,blue",  40: "yellow,blue",
   41: "white,blue",  42: "white,blue",   43: "yellow,blue",  44: "yellow,blue",
   45: "white,green", 46: "white,green",  47: "white,green",  48: "yellow,blue",
   49: "yellow,green",50: "yellow,green", 51: "white,blue",
}

# 我读得相对没把握的（反光较强或字色曾误读），提示重点核对
FLAG = {4, 12, 25, 27, 37, 38, 49, 50}


def main():
    with io.open(os.path.join(L2, "label_v2.txt"), encoding="utf-8") as f:
        txt = f.read()
    id2photo = {}
    for m in re.finditer(r"^#(\d+)\s+(CAP\S+\.jpg)", txt, re.M):
        id2photo[int(m.group(1))] = m.group(2)
    assert len(id2photo) == 51, len(id2photo)

    # 提案表
    L = [
        "# 照片级标注提案（机器目视读数，待你核对）",
        "#",
        "# 背景：每张照片确定有 2 颗棋子，全是【排长】，只有 4 种配色。",
        "#       我只需要判每张的【两颗底色】，字色由配色固定推出。",
        "#",
        "# 我已犯过的错：#04 / #12 把黄底棋子读成'黄底白字'，",
        "#   实际是黄底绿字（反光把绿字冲淡成白）。你已确认没有黄底白字棋子。",
        "#   因此【字色】一律不采信我的读数，只用底色。",
        "#",
        "# 请核对 bgs 那一列。对的直接留着，写错的改成正确的两个底色，",
        "#   格式 `底色1,底色2`（用英文，逗号分隔，顺序无所谓）。",
        "#   拿不准的写 `?` 并在 note 里说明。",
        "#",
        "# 带 * 的是我读得不太有把握的（反光较强），请重点看。",
        "",
        "%-5s %-27s %-18s %s" % ("id", "photo", "bgs", "note"),
        "-" * 92,
    ]
    csv = ["image,expected"]
    for i in range(1, 52):
        photo = id2photo[i]
        bgs = READ[i]
        mark = "*" if i in FLAG else " "
        types = sorted(BG2TYPE[b] for b in bgs.split(","))
        csv.append("%s,%s" % (photo, ";".join(types)))
        L.append("#%02d%s %-27s %-18s" % (i, mark, photo, bgs))
    L.append("")
    L.append("# 配色对照（仅该用户的测试棋子，非通用规范）：")
    for b, t in sorted(BG2TYPE.items()):
        L.append("#   %-7s -> %s" % (b, t))

    with io.open(os.path.join(L2, "label_v2_proposal.txt"), "w", encoding="utf-8") as f:
        f.write("\n".join(L) + "\n")
    with io.open(os.path.join(BASE, "replay_truth_real.csv"), "w", encoding="utf-8") as f:
        f.write("\n".join(csv) + "\n")

    from collections import Counter
    c = Counter(tuple(sorted(READ[i].split(","))) for i in range(1, 52))
    print("proposal: label_v2_proposal.txt")
    print("truth csv: replay_truth_real.csv  (%d rows)" % len(csv))
    print("组合分布:")
    for k, v in c.most_common():
        print("  %-16s %2d" % ("+".join(k), v))


if __name__ == "__main__":
    main()