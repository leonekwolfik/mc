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
# Menu jest odtwarzane, gdy go brak albo gdy zmieniła się wersja poniżej.
# Poprzednia wersja zostaje zapisana jako menu.bak.
MENU_VERSION=5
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