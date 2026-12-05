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
    tar -I 'zstd -T0' -cf "$NAME.tar.zst" %s

g       Spakuj zaznaczone do tar.gz
    NAME=%{Nazwa archiwum (bez rozszerzenia)}
    tar -I pigz -cf "$NAME.tar.gz" %s

p       Spakuj zaznaczone do zip
    NAME=%{Nazwa archiwum (bez rozszerzenia)}
    zip -r "$NAME.zip" %s

7       Spakuj zaznaczone do 7z
    NAME=%{Nazwa archiwum (bez rozszerzenia)}
    7z a "$NAME.7z" %s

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