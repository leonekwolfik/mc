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

# Menu użytkownika mc (F2) z akcjami na archiwach.
# Tworzone tylko jeśli nie istnieje, żeby nie nadpisywać własnych zmian
# (np. gdy /root/.config/mc jest wolumenem).
MC_MENU="$HOME/.config/mc/menu"
if [ ! -f "$MC_MENU" ]; then
    mkdir -p "$(dirname "$MC_MENU")"
    cat > "$MC_MENU" <<'EOF'
x       Rozpakuj do podkatalogu (dowolny format)
    F=%f
    D="${F%.*}"; D="${D%.tar}"
    mkdir -p "$D" && bsdtar -xf "$F" -C "$D"

z       Spakuj zaznaczone do tar.zst
    NAME=%{Nazwa archiwum (bez rozszerzenia)}
    LVL=%{Poziom kompresji 0-19 - 0 = bez kompresji, puste = 3}
    LVL="${LVL:-3}"
    case "$LVL" in *[!0-9]*) echo "Nieprawidlowy poziom: $LVL"; exit 1;; esac
    [ "$LVL" -le 19 ] || { echo "Zakres: 0-19"; exit 1; }
    if [ "$LVL" -eq 0 ]; then
        tar -cf "$NAME.tar" %s
    else
        tar -I "zstd -T0 -$LVL" -cf "$NAME.tar.zst" %s
    fi

g       Spakuj zaznaczone do tar.gz
    NAME=%{Nazwa archiwum (bez rozszerzenia)}
    LVL=%{Poziom kompresji 0-9 - 0 = bez kompresji, puste = 6}
    LVL="${LVL:-6}"
    case "$LVL" in *[!0-9]*) echo "Nieprawidlowy poziom: $LVL"; exit 1;; esac
    [ "$LVL" -le 9 ] || { echo "Zakres: 0-9"; exit 1; }
    if [ "$LVL" -eq 0 ]; then
        tar -cf "$NAME.tar" %s
    else
        tar -I "pigz -$LVL" -cf "$NAME.tar.gz" %s
    fi

p       Spakuj zaznaczone do zip
    NAME=%{Nazwa archiwum (bez rozszerzenia)}
    LVL=%{Poziom kompresji 0-9 - 0 = bez kompresji, puste = 6}
    LVL="${LVL:-6}"
    case "$LVL" in *[!0-9]*) echo "Nieprawidlowy poziom: $LVL"; exit 1;; esac
    [ "$LVL" -le 9 ] || { echo "Zakres: 0-9"; exit 1; }
    zip -r -"$LVL" "$NAME.zip" %s

7       Spakuj zaznaczone do 7z
    NAME=%{Nazwa archiwum (bez rozszerzenia)}
    LVL=%{Poziom kompresji 0-9 - 0 = bez kompresji, puste = 5}
    LVL="${LVL:-5}"
    case "$LVL" in *[!0-9]*) echo "Nieprawidlowy poziom: $LVL"; exit 1;; esac
    [ "$LVL" -le 9 ] || { echo "Zakres: 0-9"; exit 1; }
    7z a -mx="$LVL" "$NAME.7z" %s

i       Utwórz obraz ISO z zaznaczonych
    NAME=%{Nazwa pliku ISO (bez rozszerzenia)}
    LABEL=%{Etykieta woluminu - max 32 znaki, puste = nazwa pliku}
    LABEL="${LABEL:-$NAME}"
    LABEL=$(printf %s "$LABEL" | cut -c1-32)
    set --
    for f in %s; do set -- "$@" "$(basename "$f")=$f"; done
    xorriso -as mkisofs -r -J -joliet-long -V "$LABEL" -graft-points -o "$NAME.iso" "$@"

l       Zawartość archiwum (lista)
    bsdtar -tvf %f | less
EOF
fi

# Tryb testowy - tylko wykryj katalog, nie uruchamiaj ttyd
if [ "$ENTRYPOINT_TEST_MODE" = "1" ]; then
    echo "$START_DIR"
    exit 0
fi

exec ttyd -W tmux -u new-session -A -s mc "mc \"$START_DIR\"; bash"