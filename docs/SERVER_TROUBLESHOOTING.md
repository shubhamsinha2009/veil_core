# Server & Tunnel Troubleshooting Guide

If you see a **502 Bad Gateway**, **Port already in use**, or clients fail to connect to `veil_server`, follow these steps to diagnose and reset your environment.

---

## 1. Local Development (`veil_server`)

### Clear Port Conflicts
Make sure no stale `veil_server` or tunnel process is still bound to port `8080` (or `8081`):

```bash
# Linux / macOS
lsof -i :8080
pkill -f veil_server || true
pkill -f ngrok || true
```

```powershell
# Windows PowerShell
netstat -ano | findstr :8080
taskkill /F /IM veil_server.exe /T 2>$null
taskkill /F /IM ngrok.exe /T 2>$null
```

### Start the Rust Server
```bash
cd veil_server
ALLOW_MOCK_AUTH=true RUST_LOG=veil_server=debug,tower_http=info cargo run
```

**Verify:**
- Log output includes `Veil Rust Server v... listening on 0.0.0.0:8080`.
- `curl http://127.0.0.1:8080/health` returns `{"service":"veil_server","status":"ok"}`.

---

## 2. Tunneling with ngrok (Wireless Device Testing)

Always target the exact `PORT` `veil_server` is listening on (`8080` by default):

```bash
ngrok http 8080
```

**Verify:**
1. Note the HTTPS forwarding URL (e.g., `https://your-tunnel.ngrok-free.app`).
2. Open [http://127.0.0.1:4040](http://127.0.0.1:4040) to inspect live HTTP/WebSocket traffic.
3. Point the Flutter client to `wss://your-tunnel.ngrok-free.app/ws` and `https://your-tunnel.ngrok-free.app/api`.

---

## 3. Production VPS (`systemd` + `nginx`)

### Check Service & Logs
```bash
sudo systemctl status veil_server.service
sudo journalctl -u veil_server.service -n 100 --no-pager
```

### Check Local Health & Nginx Config
```bash
# Prod backend (port 8081) and Dev backend (port 8080)
curl -fsS http://127.0.0.1:8081/health
curl -fsS http://127.0.0.1:8080/health

# Validate Nginx configuration before reloading
sudo nginx -t && sudo systemctl reload nginx
```

### Check SQLite & Avatar Backups
```bash
sudo systemctl status veil-backup.timer
sudo journalctl -u veil-backup.service -n 50 --no-pager
```

---

## 4. Common Fixes Summary

| Symptom | Probable Cause | Fix |
| :--- | :--- | :--- |
| **502 Bad Gateway** | `veil_server` stopped or Nginx upstream port mismatch (`8081` prod / `8080` dev) | Check `systemctl status veil_server` or restart `cargo run` on matching port |
| **Address already in use** | Previous `veil_server` instance still running | Stop existing process or change `PORT` env var |
| **`AUTH_FAILED` in local dev** | Client sent mock token while `ALLOW_MOCK_AUTH` is `false` | Export `ALLOW_MOCK_AUTH=true` for local testing (never in prod) |
| **WebSocket drops after idle** | Missing `Upgrade`/`Connection` headers or short Nginx read timeout | Verify `nginx_production.conf` (`proxy_read_timeout 3600s;`) |
| **404 on uploaded avatars** | Missing `/uploads/` proxy or mismatched `UPLOAD_DIR` | Ensure `/uploads/` location is active in `nginx_production.conf` and `UPLOAD_DIR` is writable |
| **Connection refused from emulator** | Using `localhost` inside Android emulator | Use `ws://10.0.2.2:8080/ws` (Android emulator) or LAN IP / ngrok WSS URL (physical device) |
