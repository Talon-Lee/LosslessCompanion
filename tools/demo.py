"""Makes a made-up music library for previews: python3 demo.py <folder>. Then run the preview with LC_DATA=<folder>/data."""
import colorsys, concurrent.futures as cf, hashlib, json, math, os, random, subprocess, sys, time
import numpy as np
from PIL import Image, ImageDraw, ImageFont

root = sys.argv[1]
music, data, tmp = (os.path.join(root, n) for n in ("music", "data", "tmp"))
for d in (music, data, tmp): os.makedirs(d, exist_ok=True)
SANS, SERIF = "/usr/share/fonts/opentype/noto/NotoSansCJK-Bold.ttc", "/usr/share/fonts/opentype/noto/NotoSerifCJK-Bold.ttc"

# title, artist, genre, year, rate, bits, hue, style, songs, on Apple Music too, on disk
ALBUMS = [
    ("潮間帶", "島嶼房間", "獨立搖滾", 2023, 48000, 24, .55, "sea", "潮間帶 夜行渡輪 鹽 第三個浪 防波堤 看不見的岸 玻璃海 月台 退潮之後", 1, 1),
    ("南方來信", "島嶼房間", "獨立搖滾", 2020, 44100, 24, .08, "sun", "南方來信 午後雷陣雨 冷氣壞掉的夏天 騎樓 芒果樹下 晚安高雄 長途電話", 1, 1),
    ("Quiet Machines", "Hollow Pines", "Alternative", 2021, 96000, 24, .62, "grid", "Quiet Machines|Paper Weather|Low Tide Radio|Northbound|A Room With No Clock|Static Garden|Slow Light|Copper Wire|Afterimage", 1, 1),
    ("Small Hours", "Hollow Pines", "Alternative", 2018, 44100, 16, .75, "moon", "Small Hours|Last Train Home|Winter Coats|Undertow|Window Seat|Half Asleep", 1, 1),
    ("夜の図書館", "水無瀬ミオ", "J-Pop", 2024, 96000, 24, .68, "book", "夜の図書館 金木犀 終電のあと 硝子の雨 ひとりごと 青い栞 灯台 月と珈琲", 1, 1),
    ("透明な朝", "水無瀬ミオ", "J-Pop", 2022, 48000, 24, .5, "ring", "透明な朝 自転車 夏の終わり 手紙 風船 遠い花火", 1, 1),
    ("Études for a Rainy City", "Clara Voss", "古典", 2019, 192000, 24, .1, "keys", "Étude No. 1 in C Minor|Étude No. 2 in E-flat Major|Étude No. 3 in G Minor|Étude No. 4 in A Major|Étude No. 5 in F-sharp Minor|Nocturne for an Empty Street|Berceuse", 1, 1),
    ("Winter Quartets", "Orlan Quartet", "古典", 2017, 96000, 24, .58, "bars", "String Quartet No. 1: I. Adagio|String Quartet No. 1: II. Scherzo|String Quartet No. 1: III. Largo|String Quartet No. 1: IV. Finale|String Quartet No. 2: I. Allegro|String Quartet No. 2: II. Andante", 0, 1),
    ("Iron Orchard", "Vantablood", "Metal", 2016, 44100, 16, .0, "shard", "Iron Orchard|Teeth of the Harvest|Black Loam|Scythe Song|Rust Communion|Furnace Lullaby|Ashfall", 1, 1),
    ("Blue Hour Sessions", "Mercer & Lowe", "Jazz", 2015, 88200, 24, .6, "moon", "Blue Hour|Corner Table|Rain on Fifth|Velvet Rope|Walking Home Slowly|Last Call", 1, 1),
    ("星期三咖啡館", "林間小路", "華語流行", 2019, 44100, 16, .06, "sun", "星期三咖啡館 慢半拍 靠窗的位置 雨傘 沒有寄出的信 散步 打烊", 1, 1),
    ("霧中列車", "林間小路", "華語流行", 2025, 48000, 24, .4, "bars", "霧中列車 山洞 海線 便當 下一站 隧道盡頭 回家", 1, 1),
    ("Analog Summer", "Kite Season", "Electronic", 2022, 44100, 24, .92, "grid", "Analog Summer|Tape Hiss|Sunroof|Polaroid|Neon Pool|Fade Out", 1, 1),
    ("Lanterns", "Ayla Reyes", "Folk", 2014, 44100, 16, .12, "ring", "Lanterns|Harbor Town|Wildflower Honey|Old Letters|The Long Way Down|Sparrow", 1, 1),
    ("城市練習曲", "合輯", "華語流行", 2021, 44100, 16, .83, "shard", "第一首歌 捷運末班車 屋頂 便利商店 斑馬線 夜景", 0, 1),
    ("Paper Cranes", "Neon Heron", "Electronic", 2023, 0, 0, .87, "sea", "Paper Cranes|River Lamps|Vending Light|Night Market|Slow Bamboo", 1, 0),
    ("遠光燈", "島嶼房間", "獨立搖滾", 2025, 0, 0, .15, "keys", "遠光燈 省道 休息站", 1, 0),
    ("Afterglow", "Hollow Pines", "Alternative", 2025, 0, 0, .95, "sun", "Afterglow|Second Skyline|Hours", 1, 0),
    ("星の庭", "水無瀬ミオ", "J-Pop", 2025, 0, 0, .72, "moon", "星の庭 流星群 眠る街", 1, 0),
]


def rgb(h, s, v):
    return tuple(int(c * 255) for c in colorsys.hsv_to_rgb(h % 1, s, v))


def cover(i, a):
    title, hue, style = a[0], a[6], a[7]
    n, r = 800, random.Random(i * 7 + 3)
    y, x = np.mgrid[0:n, 0:n] / n
    dark = r.random() < .55
    top, low = (rgb(hue, .55, .16), rgb(hue + .05, .6, .42)) if dark else (rgb(hue, .16, .95), rgb(hue + .04, .42, .82))
    t = (y + .25 * np.sin(x * 3 + i))[..., None].clip(0, 1)
    im = Image.fromarray((np.array(top) * (1 - t) + np.array(low) * t).astype("uint8"))
    d = ImageDraw.Draw(im, "RGBA")
    ink = (245, 240, 230) if dark else (30, 28, 32)
    hot = rgb(hue + .5, .7, .9)
    if style == "sea":
        for k in range(14):
            yy = 380 + k * 32
            wave = [(px, yy + math.sin(px / (60 + k * 9) + k * 1.7) * (10 + k)) for px in range(0, n + 1, 8)]
            d.polygon([(0, n), *wave, (n, n)], fill=rgb(hue + k * .006, .6, .75 - k * .04) + (90,))
        d.ellipse((520, 120, 660, 260), fill=hot + (235,))
    elif style == "sun":
        d.ellipse((180, 190, 620, 630), fill=hot + (255,))
        for k in range(9): d.rectangle((0, 430 + k * 34, n, 435 + k * 37), fill=low + (255,))
    elif style == "grid":
        for gx in range(8):
            for gy in range(7):
                s = 34 * abs(math.sin(gx * .8 + gy * .55 + i)) + 5
                cx, cy = 100 + gx * 86, 100 + gy * 86
                d.rectangle((cx - s, cy - s, cx + s, cy + s), fill=(hot if (gx + gy * 3) % 11 == 0 else ink) + (215,))
    elif style == "moon":
        d.ellipse((230, 170, 570, 510), fill=ink + (240,))
        d.ellipse((310, 130, 640, 460), fill=top + (255,))
        for _ in range(70):
            sx, sy = r.random() * n, r.random() * n
            d.ellipse((sx, sy, sx + 3, sy + 3), fill=ink + (150,))
    elif style == "book":
        for k in range(17):
            tall = r.randint(190, 420)
            d.rectangle((60 + k * 40, 640 - tall, 94 + k * 40, 640), fill=rgb(hue + r.uniform(-.12, .12), .55, r.uniform(.35, .95)) + (255,))
        d.rectangle((0, 640, n, 660), fill=ink + (255,))
    elif style == "ring":
        for k in range(9): d.ellipse((130 + k * 30, 130 + k * 30, 670 - k * 30, 670 - k * 30), outline=(hot if k == 4 else ink) + (230,), width=5 + k)
    elif style == "keys":
        for k in range(12): d.rectangle((40 + k * 61, 210, 94 + k * 61, 640), fill=(250, 248, 242, 255))
        for k in (0, 1, 3, 4, 5, 7, 8, 10): d.rectangle((79 + k * 61, 210, 113 + k * 61, 460), fill=(24, 22, 26, 255))
    elif style == "bars":
        for k in range(26):
            tall = 60 + 250 * abs(math.sin(k * .37 + i))
            d.rounded_rectangle((70 + k * 26, 400 - tall, 82 + k * 26, 400 + tall), 6, fill=(hot if k == 13 else ink) + (225,))
    elif style == "shard":
        for _ in range(22):
            cx, cy, a0 = r.randint(80, 720), r.randint(80, 620), r.random() * 6.28
            points = [(cx + math.cos(a0 + q * 2.1) * r.randint(50, 190), cy + math.sin(a0 + q * 2.1) * r.randint(50, 190)) for q in range(3)]
            d.polygon(points, fill=rgb(hue + r.uniform(-.05, .05), .7, r.uniform(.2, .95)) + (170,))
    d.text((44, 700), title, font=ImageFont.truetype(SERIF if style in ("book", "keys", "moon") else SANS, 46 if len(title) < 16 else 34), fill=ink)
    grain = np.random.default_rng(i).normal(0, 5, (n, n, 1))
    f = os.path.join(tmp, f"cover{i}.jpg")
    Image.fromarray((np.asarray(im).astype("int16") + grain).clip(0, 255).astype("uint8")).save(f, quality=88)
    return f


def loud(path, seconds, rate, seed):
    """Verse, chorus, verse, chorus: something for the waveform and the needles."""
    r = np.random.default_rng(seed)
    t = np.arange(int(seconds * rate)) / rate
    out = np.zeros_like(t)
    for k, f in enumerate((110, 164.8, 220, 277.2, 329.6, 440)): out += np.sin(2 * np.pi * f * t + k) * (.5 + .5 * np.sin(2 * np.pi * t / (7 + k))) / (k + 2)
    out += np.exp(-((t * 1.9) % 1) * 7) * np.sin(2 * np.pi * 62 * t) * 1.1
    out *= np.interp(t / seconds, [0, .04, .06, .28, .30, .47, .49, .66, .68, .92, 1], [.03, .1, .3, .34, .85, .9, .28, .36, .95, 1, .02])
    marks = np.arange(0, seconds + 1)
    out *= np.interp(t, marks, .72 + .28 * r.random(len(marks))) * .3
    np.stack([out, out * .93], 1).astype("<f4").tofile(path)


def safe(s):
    return s.replace("/", "-").replace(":", " -")


def make(job):
    out, tags, seconds, rate, bits, art, pcm = job
    if os.path.exists(out): return
    src = ["-f", "f32le", "-ar", str(rate), "-ac", "2", "-i", pcm] if pcm else ["-f", "lavfi", "-t", str(seconds), "-i", f"anullsrc=r={rate}:cl=stereo"]
    meta = [x for k, v in tags.items() for x in ("-metadata", f"{k}={v}")]
    fmt = ["-sample_fmt", "s16"] if bits == 16 else ["-sample_fmt", "s32", "-bits_per_raw_sample", "24"]
    subprocess.run(["ffmpeg", "-v", "error", "-y", *src, "-i", art, "-map", "0:a", "-map", "1:v", "-c:a", "flac", "-compression_level", "0", *fmt, "-c:v", "copy", "-disposition:v", "attached_pic", *meta, out], check=True)


rnd = random.Random(5)
jobs, library, stamp = [], [], time.time()
for i, a in enumerate(ALBUMS):
    title, artist, genre, year, rate, bits, _, _, songs, apple, disk = a
    songs = songs.split("|") if "|" in songs else songs.split()
    art = cover(i, a)
    folder = os.path.join(music, safe(artist), safe(title))
    if disk: os.makedirs(folder, exist_ok=True)
    guests = ["午夜電台", "許靜", "The Parasols", "阿默", "白噪音", "小滿"] if artist == "合輯" else None
    for n, s in enumerate(songs, 1):
        seconds = rnd.randint(150, 330)
        who = guests[n - 1] if guests else artist
        if disk:
            tags = dict(title=s, artist=who, album=title, album_artist="Various Artists" if guests else artist, track=n, disc=1, date=year, genre=genre, composer="許靜" if genre == "華語流行" else artist)
            if guests: tags["compilation"] = 1
            pcm = None
            if (i, n) in ((0, 1), (0, 2), (4, 1), (2, 1)):
                pcm = os.path.join(tmp, f"{i}-{n}.f32")
                loud(pcm, seconds, rate, i * 10 + n)
            jobs.append((os.path.join(folder, f"{n:02d} {safe(s)}.flac"), tags, seconds, rate, bits, art, pcm))
        if apple:
            pid = hashlib.md5(f"{title}{n}".encode()).hexdigest()[:16].upper()
            library.append(dict(position=len(library), trackId=pid, title=s, artist=who, albumArtist=artist, album=title, duration=seconds + rnd.random() * .4, trackNumber=n, discNumber=1, year=year, genre=genre,
                                isFavorite=rnd.random() < .4, dateAdded=stamp - (len(ALBUMS) - i) * 86400 * 3 - n, isStreamable=True))
with cf.ThreadPoolExecutor(os.cpu_count()) as ex: list(ex.map(make, jobs))
for i, a in enumerate(ALBUMS):
    f = os.path.join(music, safe(a[1]), safe(a[0]))
    for n, x in enumerate(sorted(os.listdir(f)) if os.path.isdir(f) else []): os.utime(os.path.join(f, x), (stamp - i * 86400 - n,) * 2)


def pick(name, test, smart=False, fav=False):
    e = [x for x in library if test(x)]
    random.Random(len(name)).shuffle(e)
    return dict(id=hashlib.md5(name.encode()).hexdigest()[:16].upper(), name=name, isSmart=smart, isFavorites=fav, entries=[{**x, "position": k} for k, x in enumerate(e)])


lists = [pick("喜好歌曲", lambda x: x["isFavorite"], True, True), pick("中文歌", lambda x: x["genre"] in ("獨立搖滾", "華語流行")), pick("日文歌", lambda x: x["genre"] == "J-Pop"),
         pick("古典", lambda x: x["genre"] == "古典"), pick("歐美流行", lambda x: x["genre"] in ("Alternative", "Folk", "Electronic")), pick("深夜開車", lambda x: x["trackNumber"] < 3), pick("metal", lambda x: x["genre"] == "Metal")]


def save(name, value):
    with open(os.path.join(data, name), "w") as f: json.dump(value, f, ensure_ascii=False)


save("music-library-v1.json", dict(playlists=lists, library=library))
save("settings-v1.json", dict(libraryFolders=[music], language="chinese", appearance="light"))
save("folder-playlists-v1.json", [dict(id="a1", name="Hollow Pines", folder=os.path.join(music, "Hollow Pines"))])
print(len(jobs), "files,", len(library), "songs in Apple Music")
