#!/bin/bash
# entrypoint.sh

MOUNT_DIR=""

for dir in /*/; do
    dirname=$(basename "$dir")

    if grep -qx "$dirname" /etc/system_dirs_snapshot.txt; then
        continue
    fi

    [[ "$dirname" == .* ]] && continue

    MOUNT_DIR="/$dirname"
    break
done

if [ -z "$MOUNT_DIR" ]; then
    for dir in /mnt/* /opt/*; do
        [ -d "$dir" ] && MOUNT_DIR="$dir" && break
    done
fi

START_DIR="${MOUNT_DIR:-/root}"
echo "Startowanie MC w: $START_DIR"

# Zmienna dostępna dla testów bez uruchamiania ttyd
export START_DIR

# Pomocnik: pytanie z wstępnie wypełnioną, edytowalną odpowiedzią (używany w menu F2).
cat > /usr/local/bin/mc-ask <<'ASK'
#!/bin/bash
# mc-ask - pytanie z wstępnie wypełnioną, edytowalną odpowiedzią.
#   mc-ask -n "Prompt" ELEMENT...   domyślna nazwa wyliczona z elementów
#   mc-ask "Prompt" "domyślna"      domyślna podana wprost
# Odpowiedź trafia na stdout, pytanie idzie przez terminal.
if [ "$1" = "-n" ]; then
    prompt="$2"; shift 2
    if [ "$#" -eq 1 ]; then
        def=$(basename -- "$1")
        # pojedynczy plik: bez ostatniego rozszerzenia; katalog: bez zmian
        if [ -f "$1" ] && [ "${def%.*}" != "" ]; then def="${def%.*}"; fi
    else
        # kilka zaznaczonych: nazwa bieżącego katalogu
        def=$(basename -- "$PWD")
    fi
    [ "$def" = "/" ] && def="archiwum"
    def="${def// /.}"
else
    prompt="$1"; def="$2"
fi

ans=""
if (exec </dev/tty) 2>/dev/null; then
    read -r -e -i "$def" -p "$prompt: " ans </dev/tty
else
    ans="$def"   # brak terminala (np. CI): użyj domyślnej
fi
printf '%s\n' "${ans:-$def}"
ASK
chmod +x /usr/local/bin/mc-ask

# Menu użytkownika mc (F2) z akcjami na archiwach.
# Tworzone tylko jeśli nie istnieje, żeby nie nadpisywać własnych zmian
# (np. gdy /root/.config/mc jest wolumenem).
# Pomocnik: osobne archiwum dla każdego katalogu (menu F2, pozycja 'e').
cat > /usr/local/bin/mc-pack-each <<'PACK'
#!/bin/bash
# mc-pack-each [KATALOG...]
# Tworzy osobne archiwum dla każdego katalogu (kat1 -> kat1.7z, kat2 -> kat2.7z ...).
# Bez argumentów: wszystkie podkatalogi bieżącego katalogu.
# Pytania: tylko format i poziom kompresji. Nazwy: nazwa katalogu, spacje -> kropki.
# Postęp: 7z i iso - procenty, tar.* - pasek pv (jeśli jest), zip - kropki.
# Zmienne MC_PACK_FMT i MC_PACK_LVL pomijają pytania (przydatne w CI).

dirs=()
if [ "$#" -gt 0 ]; then
    for x in "$@"; do [ -d "$x" ] && dirs+=("${x%/}"); done
    [ "${#dirs[@]}" -gt 0 ] || { echo "Wśród zaznaczonych nie ma katalogów."; exit 1; }
else
    for x in */; do [ -d "$x" ] && dirs+=("${x%/}"); done
    [ "${#dirs[@]}" -gt 0 ] || { echo "Brak podkatalogów w tym katalogu."; exit 1; }
fi

fmt="${MC_PACK_FMT:-$(mc-ask "Format: 7z zip tar.zst tar.gz tar iso (${#dirs[@]} kat.)" 7z)}"
case "$fmt" in
    7z)      max=9;  def=5 ;;
    zip)     max=9;  def=6 ;;
    tar.gz)  max=9;  def=6 ;;
    tar.zst) max=19; def=3 ;;
    tar|iso) max="";  def="" ;;
    *) echo "Nieznany format: $fmt"; exit 1 ;;
esac

lvl=""
if [ -n "$max" ]; then
    lvl="${MC_PACK_LVL:-$(mc-ask "Poziom kompresji 0-$max (0 = bez kompresji)" "$def")}"
    lvl="${lvl:-$def}"
    case "$lvl" in ''|*[!0-9]*) echo "Nieprawidłowy poziom: $lvl"; exit 1 ;; esac
    [ "$lvl" -le "$max" ] || { echo "Zakres: 0-$max"; exit 1; }
fi

human() {
    awk -v b="$1" 'BEGIN { split("B KB MB GB TB", u, " "); i = 1
        while (b >= 1024 && i < 5) { b /= 1024; i++ }
        if (i == 1) printf "%d %s", b, u[i]; else printf "%.1f %s", b, u[i] }'
}

# Pasek postępu z xorriso: jedna linia z procentami, błędy w osobnych liniach.
iso_progress() {
    awk '/FAILURE|SORRY|ERROR/ { printf "\n   %s\n", $0; fflush(); next }
         match($0, /[0-9]+(\.[0-9]+)?% done/) {
             printf "\r   %s   ", substr($0, RSTART, RLENGTH); fflush() }
         END { printf "\r%20s\r", "" }'
}

# Wynik potoku: 0 tylko gdy wszystkie jego elementy zakończyły się sukcesem.
pipe_ok() { local c; for c in "$@"; do [ "$c" -eq 0 ] || return 1; done; }

ok=0; skip=0; fail=0; n=0; total=${#dirs[@]}
for d in "${dirs[@]}"; do
    n=$((n+1))
    base="${d// /.}"
    ext="$fmt"
    # poziom 0 dla tar.* oznacza zwykły .tar
    if [ "$lvl" = "0" ] && { [ "$fmt" = "tar.zst" ] || [ "$fmt" = "tar.gz" ]; }; then ext="tar"; fi
    out="$base.$ext"
    if [ -e "$out" ]; then
        echo "[$n/$total] POMIJAM $d ($out już istnieje)"; skip=$((skip+1)); continue
    fi

    kb=$(du -sk -- "$d" 2>/dev/null | cut -f1); sz=$(( ${kb:-0} * 1024 ))
    echo "[$n/$total] $d ($(human "$sz")) -> $out"

    pvargs=(-N "$base"); [ "$sz" -gt 0 ] && pvargs+=(-s "$sz")
    rc=0
    case "$fmt" in
        7z)  # procenty i bieżący plik, bez nagłówka
             7z a -bso0 -bsp1 -mx="$lvl" "$out" "./$d"; rc=$? ;;
        zip) # jedna kropka co 20 MB
             zip -r -q -"$lvl" -dg -ds 20m "$out" "./$d"; rc=$?; echo ;;
        iso) label=$(printf %s "$base" | cut -c1-32)
             xorriso -as mkisofs -r -J -joliet-long -iso-level 3 -V "$label" \
                 -graft-points -o "$out" "$d=$d" 2>&1 | iso_progress
             pipe_ok "${PIPESTATUS[@]}"; rc=$? ;;
        tar|tar.gz|tar.zst)
             if command -v pv >/dev/null 2>&1; then
                 case "$ext" in
                     tar)     tar -cf - -- "$d" | pv "${pvargs[@]}" > "$out" ;;
                     tar.gz)  tar -cf - -- "$d" | pv "${pvargs[@]}" | pigz -"$lvl" -c > "$out" ;;
                     tar.zst) tar -cf - -- "$d" | pv "${pvargs[@]}" | zstd -T0 -q -"$lvl" -c > "$out" ;;
                 esac
                 pipe_ok "${PIPESTATUS[@]}"; rc=$?
             else   # bez pv: bez paska postępu
                 case "$ext" in
                     tar)     tar -cf "$out" -- "$d" ;;
                     tar.gz)  tar -I "pigz -$lvl" -cf "$out" -- "$d" ;;
                     tar.zst) tar -I "zstd -T0 -$lvl" -cf "$out" -- "$d" ;;
                 esac; rc=$?
             fi ;;
    esac
    if [ "$rc" -eq 0 ]; then ok=$((ok+1)); else echo "   BŁĄD przy $d"; rm -f "$out"; fail=$((fail+1)); fi
done

echo
echo "Gotowe: utworzono $ok, pominięto $skip, błędy $fail."
if (exec </dev/tty) 2>/dev/null; then
    read -r -n1 -s -p "Naciśnij dowolny klawisz..." </dev/tty; echo
fi
[ "$fail" -eq 0 ]
PACK
chmod +x /usr/local/bin/mc-pack-each

# Menu jest odtwarzane, gdy go brak albo gdy zmieniła się wersja poniżej.
# Poprzednia wersja zostaje zapisana jako menu.bak.
MENU_VERSION=6
MC_MENU="$HOME/.config/mc/menu"
MC_MENU_VER="$HOME/.config/mc/.menu-version"
if [ ! -f "$MC_MENU" ] || [ "$(cat "$MC_MENU_VER" 2>/dev/null)" != "$MENU_VERSION" ]; then
    mkdir -p "$(dirname "$MC_MENU")"
    [ -f "$MC_MENU" ] && cp "$MC_MENU" "$MC_MENU.bak"
    cat > "$MC_MENU" <<'EOF'
x       Rozpakuj do podkatalogu (dowolny format)
    F=%f
    D="${F%.*}"; D="${D%.tar}"
    mkdir -p "$D" && bsdtar -xf "$F" -C "$D"

z       Spakuj zaznaczone do tar.zst
    NAME=$(mc-ask -n "Nazwa archiwum (bez rozszerzenia)" %s)
    LVL=$(mc-ask "Poziom kompresji 0-19 (0 = bez kompresji)" 3)
    LVL="${LVL:-3}"
    case "$LVL" in *[!0-9]*) echo "Nieprawidlowy poziom: $LVL"; exit 1;; esac
    [ "$LVL" -le 19 ] || { echo "Zakres: 0-19"; exit 1; }
    if [ "$LVL" -eq 0 ]; then
        tar -cf "$NAME.tar" %s
    else
        tar -I "zstd -T0 -$LVL" -cf "$NAME.tar.zst" %s
    fi

g       Spakuj zaznaczone do tar.gz
    NAME=$(mc-ask -n "Nazwa archiwum (bez rozszerzenia)" %s)
    LVL=$(mc-ask "Poziom kompresji 0-9 (0 = bez kompresji)" 6)
    LVL="${LVL:-6}"
    case "$LVL" in *[!0-9]*) echo "Nieprawidlowy poziom: $LVL"; exit 1;; esac
    [ "$LVL" -le 9 ] || { echo "Zakres: 0-9"; exit 1; }
    if [ "$LVL" -eq 0 ]; then
        tar -cf "$NAME.tar" %s
    else
        tar -I "pigz -$LVL" -cf "$NAME.tar.gz" %s
    fi

p       Spakuj zaznaczone do zip
    NAME=$(mc-ask -n "Nazwa archiwum (bez rozszerzenia)" %s)
    LVL=$(mc-ask "Poziom kompresji 0-9 (0 = bez kompresji)" 6)
    LVL="${LVL:-6}"
    case "$LVL" in *[!0-9]*) echo "Nieprawidlowy poziom: $LVL"; exit 1;; esac
    [ "$LVL" -le 9 ] || { echo "Zakres: 0-9"; exit 1; }
    zip -r -"$LVL" "$NAME.zip" %s

7       Spakuj zaznaczone do 7z
    NAME=$(mc-ask -n "Nazwa archiwum (bez rozszerzenia)" %s)
    LVL=$(mc-ask "Poziom kompresji 0-9 (0 = bez kompresji)" 5)
    LVL="${LVL:-5}"
    case "$LVL" in *[!0-9]*) echo "Nieprawidlowy poziom: $LVL"; exit 1;; esac
    [ "$LVL" -le 9 ] || { echo "Zakres: 0-9"; exit 1; }
    7z a -mx="$LVL" "$NAME.7z" %s

i       Utwórz obraz ISO z zaznaczonych
    NAME=$(mc-ask -n "Nazwa pliku ISO (bez rozszerzenia)" %s)
    LABEL="$NAME"
    LABEL="${LABEL:-$NAME}"
    LABEL=$(printf %s "$LABEL" | cut -c1-32)
    set --
    for f in %s; do set -- "$@" "$(basename "$f")=$f"; done
    xorriso -as mkisofs -r -J -joliet-long -iso-level 3 -V "$LABEL" -graft-points -o "$NAME.iso" "$@"

e       Spakuj każdy katalog osobno (zaznaczone lub wszystkie)
    mc-pack-each %t

l       Zawartość archiwum (lista)
    bsdtar -tvf %f | less
EOF
    echo "$MENU_VERSION" > "$MC_MENU_VER"
fi

# Tryb testowy - tylko wykryj katalog, nie uruchamiaj ttyd
if [ "$ENTRYPOINT_TEST_MODE" = "1" ]; then
    echo "$START_DIR"
    exit 0
fi

exec ttyd -W tmux -u new-session -A -s mc "mc \"$START_DIR\"; bash"