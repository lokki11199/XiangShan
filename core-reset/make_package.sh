#!/bin/bash
# Builds the delivery package of version v6 (reset of XSCore alone) from the COMMITTED tree (HEAD):
#   build/kmh_core_reset_v6/   and   build/kmh_core_reset_v6.zip
# Rerun it after new results are committed in core-reset/verification: README.md is regenerated from them.
set -e
REPO=$(cd "$(dirname "$0")/.." && pwd)
BASE=f2145ad   # base of the patch (kunminghu-v2); the originals of the package come from it too
NAME=kmh_core_reset_v6
OUT=$REPO/build/$NAME
cd "$REPO"
rm -rf "$OUT" "$OUT.zip"
mkdir -p "$OUT/XiangShan" "$OUT/_original/XiangShan" "$OUT/verification"

# 1. changed files of src/ (HEAD) and the same files at the base
n=0; no=0
for f in $(git diff --name-only $BASE HEAD --ignore-submodules -- src/); do
  git cat-file -e "HEAD:$f" 2>/dev/null || { echo "ERROR: $f is deleted by the patch, the installer cannot do that"; exit 1; }
  mkdir -p "$OUT/XiangShan/$(dirname "$f")"
  git show "HEAD:$f" > "$OUT/XiangShan/$f"
  n=$((n+1))
  if git cat-file -e "$BASE:$f" 2>/dev/null; then
    mkdir -p "$OUT/_original/XiangShan/$(dirname "$f")"
    git show "$BASE:$f" > "$OUT/_original/XiangShan/$f"
    no=$((no+1))
  fi
done
echo "changed files: $n ($no existing at $BASE, $((n-no)) new)"
[ $n = 13 ] || { echo "ERROR: 13 files expected, the patch has $n (update this script and the documents)"; exit 1; }

# 2. patch
git diff $BASE HEAD --ignore-submodules -- src/ > "$OUT/core-reset.patch"

# 3. PDF (the committed version)
if git cat-file -e HEAD:core-reset/xscore_reset_v6.pdf 2>/dev/null; then git show HEAD:core-reset/xscore_reset_v6.pdf > "$OUT/xscore_reset_v6.pdf"; else echo "WARNING: xscore_reset_v6.pdf is not committed"; fi

# 4. verification: the tracked files of HEAD (no build/, no sby work directories) and DESIGN.md
VO=$OUT/verification
git archive HEAD core-reset/verification | tar -x -C "$VO" --strip-components=2
rm -f "$VO/.gitignore"
git show HEAD:core-reset/DESIGN.md > "$OUT/DESIGN.md"
chmod +x "$VO"/check.sh "$VO"/scripts/*.sh "$VO"/formal/*.sh 2>/dev/null || true

# 4b. the AsciiDoc version of the document (.adoc, docinfo.html, README.md, images/), from HEAD; no HTML is built
git cat-file -e HEAD:core-reset/doc/adoc 2>/dev/null || { echo "ERROR: core-reset/doc/adoc is not committed"; exit 1; }
mkdir -p "$OUT/adoc"
git archive HEAD core-reset/doc/adoc | tar -x -C "$OUT/adoc" --strip-components=3
nd=$(find "$OUT/adoc/images" -name '*.drawio' | wc -l); ns=$(find "$OUT/adoc/images" -name '*.svg' | wc -l)
[ "$nd" = 10 ] && [ "$ns" = 10 ] || { echo "ERROR: 10 .drawio and 10 .svg expected in adoc/images, found $nd and $ns"; exit 1; }
for f in "$OUT"/adoc/images/*.drawio; do
  [ -f "${f%.drawio}.svg" ] || { echo "ERROR: no .svg next to $(basename "$f")"; exit 1; }
done

# 5. install.sh
cat > "$OUT/install.sh" <<'EOT'
#!/bin/bash
# Installs the reset of XSCore alone, version v6, into a XiangShan kunminghu-v2 tree at f2145ad:
#   - XSCore (core + L1) is reset by debug_reset / hartreset / a cluster request; L2 and the CHI port keep running.
#   - The reset is a level: at least 100 cycles and as long as the request is held.
#   - Default (CoreResetKeepL1 = false): FULL, L1D is reset together with the core; the gate in front of L1D answers
#     Probes with ProbeAck NtoN while XSCore is isolated. No flush, no sweep.
#   - CoreResetKeepL1 = true: KEEP, meta, error flags and tags of L1D are in the tile reset domain, the arrays are
#     frozen while XSCore is isolated, a Probe waits in L2.
#   - 13 files of src/: 12 upstream files are replaced, xiangshan/CoreReset.scala is new.
# usage: ./install.sh /path/to/XiangShan [--force]
#   Every file to be replaced must be either the upstream file of f2145ad or already the one of this package;
#   otherwise (local changes, another base, an earlier delivery of this work) nothing is copied.
#   --force: overwrite anyway (the result may not build)
set -e
HERE=$(cd "$(dirname "$0")" && pwd)
XS=${1:?usage: ./install.sh /path/to/XiangShan [--force]}
FORCE=0
for a in "${@:2}"; do
  case "$a" in
    --force) FORCE=1 ;;
    *) echo "unknown argument: $a"; exit 1 ;;
  esac
done
[ -f "$XS/src/main/scala/xiangshan/XSTile.scala" ] || { echo "not a XiangShan tree: $XS"; exit 1; }
if grep -q "l2_quiesce_req" "$XS/src/main/scala/xiangshan/XSTile.scala"; then
  echo "This tree has the hw-quiesce patch (reset of the whole tile). This patch is for clean upstream only."
  [ $FORCE = 1 ] || exit 1
fi
SRC="$HERE/XiangShan"; ORIG="$HERE/_original/XiangShan"
# words of this work, in any version
ANY='EnableCoreReset|CoreResetCtrl|CoreResetKeepL1|TLQuiesceGate|core_reset_req|core_reset_busy|coreResetEnabled|l1_quiesce|l1_flush|DCacheFlushUnit'
bad=0; earlier=0
for f in $(cd "$SRC" && find . -type f | sed 's|^\./||' | sort); do
  t="$XS/$f"
  if [ ! -f "$t" ]; then
    if [ -f "$ORIG/$f" ]; then echo "  MISSING in the tree: $f"; bad=1; fi
    continue
  fi
  if cmp -s "$t" "$SRC/$f"; then echo "  already as expected: $f"
  elif [ -f "$ORIG/$f" ] && cmp -s "$t" "$ORIG/$f"; then :
  elif grep -qE "$ANY" "$t"; then echo "  another version of this work, or edited by hand: $f"; earlier=1; bad=1
  else echo "  DIFFERS from f2145ad: $f"; bad=1; fi
done
# files of earlier deliveries that this one does not have: they do not build against it
for f in src/main/scala/xiangshan/cache/dcache/mainpipe/FlushUnit.scala \
         src/main/scala/xiangshan/cache/dcache/mainpipe/QuiesceUnit.scala; do
  [ -f "$XS/$f" ] && { echo "  file of an earlier delivery: $f"; earlier=1; bad=1; }
done
if [ $earlier = 1 ]; then
  echo "  Earlier deliveries were made for another base and also changed files this one does not touch:"
  echo "  restore a clean f2145ad tree (git checkout / git clean of src/) and run the installer again."
fi
if [ $bad = 1 ] && [ $FORCE = 0 ]; then
  echo "Nothing copied. Merge by hand (core-reset.patch, made against f2145ad) or rerun with --force."
  exit 1
fi
for f in $(cd "$SRC" && find . -type f | sed 's|^\./||' | sort); do
  mkdir -p "$XS/$(dirname "$f")"; cp "$SRC/$f" "$XS/$f"; echo "  installed $f"
done
echo "done. Enable with EnableCoreReset = true in SoCParameters (or 'EnableCoreReset: true' in the YAML config);"
echo "choose the L1D mode with CoreResetKeepL1 (false, default: FULL, L1D reset with the core; true: KEEP, L1D keeps its lines)."
echo "Connect ndmreset to debug_reset, hartreset[i] to hartResetReq and the cluster request to core_reset_req (see README.md)."
EOT
chmod +x "$OUT/install.sh"

# 6. README.md (Russian); the results table is filled by the readers of the PDF generator (doc/results.py): a
#    missing result, or one of the previous design, prints "нет результата" and its file is left out of the package
python3 -I - "$OUT" "$REPO" "$VO" <<'PYEOF'
import os, subprocess, sys
out, repo, ver = sys.argv[1:4]
sys.dont_write_bytecode = True
sys.path.insert(0, os.path.join(repo, 'core-reset', 'doc'))
import results as R
R.VER = ver
ND = 'нет результата'
head = subprocess.check_output(['git', '-C', repo, 'rev-parse', '--short', 'HEAD']).decode().strip()


def formal(name):
    f = R.formal(name)
    if not f or not f['main']['prove']:
        return ND
    m = f['main']
    mt = m['mutants']
    return 'prove 100 — %s, prove 16 — %s; cover %s; мутантов с контрпримером %d из %d; неожиданных %d' % (
        m['prove'].get(100, (ND,))[0], m['prove'].get(16, (ND,))[0], m['cover'][1] if m['cover'] else ND,
        sum(x[1] == 'FAIL' for x in mt), len(mt), f['final'])


def adapters():
    f = R.formal('adapters')
    if not f or not f['main']['prove']:
        return ND
    m = f['main']
    return 'prove %s; мутантов с контрпримером %d из %d' % (
        list(m['prove'].values())[0][0], sum(x[1] == 'FAIL' for x in m['mutants']), len(m['mutants']))


def equiv():
    e = R.equiv()
    if not e or not e['rows']:
        return ND
    return '%d из %d миттеров PASS' % (sum(r[2] == 'PASS' and r[4] == 'PASS' for r in e['rows']), len(e['rows']))


def regress():
    r = R.regress()
    if not r:
        return ND
    c = r['cfg'].values()
    return 'дизайн %d из %d PASS, наивный сброс воспроизведён %d из %d, мутантов поймано %d из %d' % (
        sum(x['design_pass'] for x in c), sum(x['design'] for x in c), sum(x['naive_rep'] for x in c),
        sum(x['naive'] for x in c), sum(x['mut_caught'] for x in c), sum(x['mut'] for x in c))


def soak():
    a, b = R.soak('FULL'), R.soak('CFG_KEEP')
    return 'FULL %d из %d, KEEP %d из %d' % (a['pass'], a['runs'], b['pass'], b['runs']) if a and b else ND


def script(r):
    if not r:
        return ND
    s = r['summary']
    t = '%d из %d PASS' % (s['pass'], s['runs'])
    if s['mruns']:
        t += ', мутантов поймано %d из %d' % (s['caught'], s['mruns'])
    if s['skipped']:
        t += ', пропущено %d' % s['skipped']
    return t


def rtl():
    r = R.rtl_dcache()
    if not r or not r['summary']:
        return ND
    s = r['summary']
    return '%d из %d PASS, мутантов поймано %d из %d' % (s[1], s[0], s[4], s[3])


def wfi():
    w = R.wfi()
    return 'неожиданных результатов %d' % w['unexpected'] if w else ND


rows = [
    ('формально, FULL (`fv_boundary`)', formal('f')),
    ('формально, KEEP', formal('k')),
    ('формально, гейты (`fv_adapters`)', adapters()),
    ('эквивалентность RTL ↔ модели', equiv()),
    ('регрессия на моделях', regress()),
    ('длинный прогон', soak()),
    ('Release при удержанном Probe, RTL CoupledL2', script(R.cl2())),
    ('пробуждение такта (копия исходников)', wfi()),
    ('RTL-тест DCache', rtl()),
    ('тест изоляции тайла, RTL XSTile', script(R.tile_iso())),
    ('тест BEU', script(R.beu())),
    ('отрицательная elaboration', script(R.neg_elab())),
    ('полная elaboration и идентичность RTL', 'см. `verification/results_elab.txt`' if R.elab() else ND),
]
table = '\n'.join('| %s | %s |' % (a, b) for a, b in rows)
old = sorted(n for n, s in R.STATUS.items() if s == 'old')
for n in old:
    os.remove(os.path.join(ver, n))
if old:
    print('results of the previous design left out: ' + ', '.join(old))

T = '''# Сброс XSCore без сброса L2 (XiangShan Kunminghu V2), версия v6

Сброс ядра (XSCore = ядро + L1) по `ndmreset` / `hartreset` Debug Module или по запросу кластера. L2 (CoupledL2),
CHI-порт, кредиты и LINKACTIVE тайла не сбрасываются и работают. Собрано из коммита `@HEAD@`; база: kunminghu-v2 =
f2145ad (CoupledL2 88c39b9). Описание: `xscore_reset_v6.pdf`, `adoc/` и `DESIGN.md`.

## ВНИМАНИЕ: ошибки upstream в WFIClockGate

1. С `WFIClockGate: true` XSNoCTop не собирается и без сброса ядра (`msip_mux` / `mtip_mux` читают узел внутри
   XSTileWrap; `top/XSNoCTop.scala`, строки 144–155, 159 в f2145ad).
2. Прерывания, debug и NMI остановленный такт не будят: `intSrc` (строка 167) не передан в `WfiStateNext` (строка 168).

В патче они **не исправлены** (решение пользователя). Не включайте `WFIClockGate`, пока не исправлены обе.

## Параметры

| Параметр (`SoCParameters`, ключ YAML) | По умолчанию | Смысл |
|---|---|---|
| `EnableCoreReset` | `false` | `false`: RTL как upstream. `true`: гейты, `CoreResetCtrl`, маски, порты запроса |
| `CoreResetKeepL1` | `false` | `false`: **FULL** — L1D сбрасывается с ядром; `true`: **KEEP** — L1D сохраняет строки |

`rstCycles` = 100 — аргумент `CoreResetCtrl`. Обхода (flush / sweep) L1D нет. Поддержаны XSNoCTop / XSTileWrap с CHI, L2 и
настоящей DCache; XSTop, TL-L3 и FakeDCache отвергаются `require`.

Последовательность: sIdle → sQuiesce (A некогерентных закрыт, DCache доводит начатое) → sDrain (A и B L1D закрыты) →
sIso (один такт: изоляция, сброса ещё нет) → sReset (не меньше 100 тактов и пока держат запрос) → sRelease (ждём выхода
ядра из сброса). Все выходы ядра маскируются по `busy`.

## Установка

```sh
./install.sh /path/to/XiangShan          # чистое дерево на f2145ad
```

13 файлов `src/` (12 заменяются, `xiangshan/CoreReset.scala` новый). Если хоть один из заменяемых файлов отличается от
f2145ad и от пакета (правки, другая база, прежняя поставка этой работы), ничего не копируется (`--force` — заменить всё
равно). Вместо установщика: `git apply core-reset.patch`.

## Порты и протокол запроса

| Порт (XSNoCTop / XSTileWrap / XSTile) | Что это |
|---|---|
| `debug_reset` (вход) | `ndmreset` |
| `hartResetReq` (XSTile: `hart_reset`; вход) | `hartreset[i]`; с `EnableCoreReset` сбрасывает только XSCore |
| `core_reset_req` (вход) | запрос кластера или 0 |
| `core_reset_busy` (выход) | последовательность идёт; ядро работает только при 0 |
| `core_in_reset` (выход) | сброс XSCore установлен (только sReset) |

- Запрос — уровень, не отменяется; держать до `core_reset_busy` = 1 и не меньше 16 тактов тайла.
- Только с выходов триггеров: иголка запускает полный сброс ядра.
- `reset_vector` стабилен от снятия запроса до `busy` = 0.
- Таймаута нет: если L2 или MMIO-устройство не отвечает, `busy` = 1 остаётся и отладчик не подключится — сторожевой
  таймер на кластере.
- Запрос после начала выключения питания (`l2_flush_en` = 1) не поддержан.

## Требования к прошивке: BEU

BEU с ядром не сбрасывается. До установки `mnstatus.NMIE` = 1: прочитать `accrued`, `cause`, `value`; обнулить `accrued`
и `cause`; прочитать `accrued` обратно. `cause` = 0 при `accrued[0]` = 1 — ошибка ECC ICache. Другой харт снять прерывание
BEU не может: закрыть источник в PLIC или отложить complete до `busy` = 0. Остальное (TIMER, PLIC, MSI, MMIO, sbuffer) —
`DESIGN.md`, раздел 8.

## Известные ограничения

- **FULL (по умолчанию) нарушает TileLink:** грязные строки L1D теряются; директория L2 устаревает; после AcquirePerm
  L2 может отдать чужие данные (NtoT, промах в L2) или потерять закоммиченную запись другого харта (BtoT) —
  `DESIGN.md`, 7.2.
- **KEEP:** удержанный Probe останавливает снупы на всё время сброса; нужен сторожевой таймер кластера (8.2).

## Проверка

Числа — из файлов `verification/results_*` коммита `@HEAD@`.

| Проверка | Результат |
|---|---|
@TABLE@

Запуск: `verification/check.sh --quick | --full` из дерева `<XiangShan>/core-reset/verification` с установленным
патчем (план и что не покрыто — `verification/TESTPLAN.md`, 1.3).

## Состав пакета

`XiangShan/`, `_original/XiangShan/` (из f2145ad), `core-reset.patch`, `install.sh`, `README.md`, `DESIGN.md`,
`xscore_reset_v6.pdf`, `adoc/` (тот же документ в AsciiDoc, исходники диаграмм drawio), `verification/`.
'''
open(os.path.join(out, 'README.md'), 'w').write(T.replace('@HEAD@', head).replace('@TABLE@', table))
PYEOF

# 7. zip
(cd "$REPO/build" && zip -qr "$NAME.zip" "$NAME")
echo "package: $OUT"; echo "zip: $OUT.zip"
