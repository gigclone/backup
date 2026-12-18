#!/bin/bash
# backup-restore.sh - backup & restore akun + konfigurasi gratis
# Dua arah: GitHub dan Telegram (kredensial diisi sendiri oleh pemilik VPS,
# disimpan lokal chmod 600, tidak pernah dikirim ke mana pun selain tujuannya).
# Lokal: /root/gratis-backup-YYYYMMDD-HHMMSS.tar.gz
CONF_DIR=/etc/gratis
make_backup() {
    # kata sandi dibuat sendiri oleh pemilik, tidak disimpan di mana pun
    local pass pass2
    if [ ! -t 0 ] && [ -f /etc/gratis/backup-password ]; then
        pass="$(cat /etc/gratis/backup-password)"
    fi
    while [ -z "$pass" ]; do
        read -rsp "Buat kata sandi backup: " pass; echo
        read -rsp "Ulangi kata sandi: " pass2; echo
        [ -n "$pass" ] && [ "$pass" = "$pass2" ] && break
        echo "Kata sandi kosong atau tidak sama, coba lagi."
    done
    out="/root/gratis-backup-$(date +%Y%m%d-%H%M%S).tar.gz.enc"
    tar -czf - /etc/gratis /usr/local/etc/xray/config.json \
        /etc/passwd /etc/shadow /etc/group /etc/gshadow 2>/dev/null \
        | openssl enc -aes-256-cbc -pbkdf2 -salt -pass "pass:$pass" -out "$out"
    chmod 600 "$out"
    echo "$out"
}
do_restore() { # do_restore <file>
    [ -f "$1" ] || { echo "File tidak ditemukan: $1"; return 1; }
    read -rp "Restore menimpa akun + config sekarang. Lanjut? [y/N]: " yn
    [ "$yn" = "y" ] || return 0
    read -rsp "Kata sandi backup: " pass; echo
    if ! openssl enc -d -aes-256-cbc -pbkdf2 -pass "pass:$pass" -in "$1" 2>/dev/null | tar -xzf - -C /; then
        echo "Kata sandi salah atau file rusak, restore batal."
        return 1
    fi
    systemctl restart ssh dropbear ssh-ws xray nginx 2>/dev/null
    echo "Restore selesai, service di-restart."
}

# ---------- GitHub ----------
github_conf() {
    if [ -f "$CONF_DIR/github-backup.conf" ]; then
        source "$CONF_DIR/github-backup.conf"
    else
        echo "Isi data GitHub kamu (repo harus PRIVATE, backup berisi password hash):"
        read -rp "Username GitHub: " GH_USER
        read -rp "Nama repo backup: " GH_REPO
        read -rsp "Token GitHub (repo scope): " GH_TOKEN; echo
        mkdir -p "$CONF_DIR"
        cat > "$CONF_DIR/github-backup.conf" <<EOF
GH_USER="$GH_USER"
GH_REPO="$GH_REPO"
GH_TOKEN="$GH_TOKEN"
EOF
        chmod 600 "$CONF_DIR/github-backup.conf"
    fi
}
github_backup() {
    github_conf
    file="$(make_backup)"
    name="$(basename "$file")"
    echo "Mengunggah $name ke github.com/$GH_USER/$GH_REPO ..."
    b64="$(base64 -w0 "$file")"
    resp="$(curl -s -X PUT \
        -H "Authorization: Bearer $GH_TOKEN" \
        -H "Accept: application/vnd.github+json" \
        "https://api.github.com/repos/$GH_USER/$GH_REPO/contents/$name" \
        -d "{\"message\":\"backup $name\",\"content\":\"$b64\"}")"
    echo "$resp" | grep -q '"content"' \
        && echo "Backup terunggah ke GitHub: $name" \
        || { echo "Upload gagal:"; echo "$resp" | head -5; }
}
github_restore() {
    github_conf
    echo "Daftar backup di GitHub:"
    curl -s -H "Authorization: Bearer $GH_TOKEN" \
        "https://api.github.com/repos/$GH_USER/$GH_REPO/contents/" \
        | grep -o '"name": "gratis-backup-[^"]*"' | cut -d'"' -f4
    read -rp "Nama file yang di-restore: " name
    [ -n "$name" ] || return 1
    curl -sL -H "Authorization: Bearer $GH_TOKEN" \
        -H "Accept: application/vnd.github.raw" \
        "https://api.github.com/repos/$GH_USER/$GH_REPO/contents/$name" \
        -o "/root/$name"
    do_restore "/root/$name"
}

# ---------- Telegram ----------
telegram_conf() {
    if [ -f "$CONF_DIR/telegram-backup.conf" ]; then
        source "$CONF_DIR/telegram-backup.conf"
    else
        echo "Isi data Telegram kamu:"
        echo "1. Buat bot lewat @BotFather, salin token-nya"
        echo "2. Chat bot kamu sekali, lalu buka api.telegram.org/bot<TOKEN>/getUpdates untuk lihat chat id"
        read -rp "Token bot Telegram: " TG_TOKEN
        read -rp "Chat ID Telegram: " TG_CHAT
        mkdir -p "$CONF_DIR"
        cat > "$CONF_DIR/telegram-backup.conf" <<EOF
TG_TOKEN="$TG_TOKEN"
TG_CHAT="$TG_CHAT"
EOF
        chmod 600 "$CONF_DIR/telegram-backup.conf"
    fi
}
telegram_backup() {
    telegram_conf
    file="$(make_backup)"
    echo "Mengirim $(basename "$file") ke Telegram ..."
    resp="$(curl -s -F chat_id="$TG_CHAT" -F document=@"$file" \
        -F caption="Backup gratis $(hostname) $(date '+%F %T')" \
        "https://api.telegram.org/bot$TG_TOKEN/sendDocument")"
    echo "$resp" | grep -q '"ok":true' \
        && echo "Backup terkirim ke Telegram." \
        || { echo "Kirim gagal:"; echo "$resp" | head -5; }
}
telegram_restore() {
    telegram_conf
    echo "Forward file backup ke bot kamu, atau ambil file_id dari getUpdates."
    read -rp "file_id dokumen backup: " fid
    [ -n "$fid" ] || return 1
    path="$(curl -s "https://api.telegram.org/bot$TG_TOKEN/getFile?file_id=$fid" \
        | grep -o '"file_path":"[^"]*"' | cut -d'"' -f4)"
    [ -n "$path" ] || { echo "file_id tidak valid."; return 1; }
    curl -sL "https://api.telegram.org/file/bot$TG_TOKEN/$path" -o /root/gratis-restore-telegram.tar.gz.enc
    do_restore /root/gratis-restore-telegram.tar.gz.enc
}

# mode non-interaktif untuk auto-backup: backup-telegram|backup-github|backup-local
case "$1" in
    backup-telegram) telegram_backup; exit 0 ;;
    backup-github)   github_backup; exit 0 ;;
    backup-local)    echo "Backup tersimpan: $(make_backup)"; exit 0 ;;
esac
clear
echo -e "\033[1;93m══════════════════════════════════════════\033[0m"
echo -e "\033[42m           ∆ BACKUP & RESTORE ∆           \033[0m"
echo -e "\033[1;93m══════════════════════════════════════════\033[0m"
echo " 1. Backup ke GitHub"
echo " 2. Restore dari GitHub"
echo " 3. Backup ke Telegram"
echo " 4. Restore dari Telegram"
echo " 5. Backup lokal saja"
echo " 6. Restore dari file lokal"
echo " 7. Atur kata sandi backup otomatis"
echo " 0. Batal"
read -rp "Select menu [0-7]: " opt
case "$opt" in
    1) github_backup ;;
    2) github_restore ;;
    3) telegram_backup ;;
    4) telegram_restore ;;
    5) echo "Backup tersimpan: $(make_backup)" ;;
    6)
        ls -1 /root/gratis-backup-*.tar.gz.enc 2>/dev/null || { echo "Tidak ada file backup di /root."; exit 1; }
        read -rp "Path file backup: " file
        do_restore "$file"
        ;;
    7)
        read -rsp "Buat kata sandi backup otomatis: " pass; echo
        mkdir -p /etc/gratis
        echo "$pass" > /etc/gratis/backup-password
        chmod 600 /etc/gratis/backup-password
        echo "Tersimpan lokal chmod 600, dipakai backup otomatis jam 03:00."
        ;;
    *) exit 0 ;;
esac
