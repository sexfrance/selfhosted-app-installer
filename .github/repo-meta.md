# GitHub repository settings

What to put in the repository's About box (Settings, or the gear next to
About on the main page). Not used by any script.

## Description (317 characters, GitHub allows 350)

One-command installer for self-hosted apps on any Linux server: WordPress, Nextcloud, n8n, Uptime Kuma, Vaultwarden, Portainer, Coolify, Plausible, Nginx Proxy Manager, WireGuard and Minecraft with Docker. Secure by default: each admin account exists before the app goes public, and passwords never leave your server.

## Website

https://velordp.cloud

## Topics (20, the most GitHub allows)

selfhosted, self-hosted, docker, docker-compose, installer, one-click,
wordpress, nextcloud, n8n, uptime-kuma, vaultwarden, portainer, coolify,
plausible, wireguard, nginx-proxy-manager, homelab, vps, bash, devops

## With the GitHub CLI

```bash
gh repo edit sexfrance/selfhosted-app-installer \
  --description "One-command installer for self-hosted apps on any Linux server: WordPress, Nextcloud, n8n, Uptime Kuma, Vaultwarden, Portainer, Coolify, Plausible, Nginx Proxy Manager, WireGuard and Minecraft with Docker. Secure by default: each admin account exists before the app goes public, and passwords never leave your server." \
  --homepage "https://velordp.cloud" \
  --add-topic selfhosted,self-hosted,docker,docker-compose,installer,one-click,wordpress,nextcloud,n8n,uptime-kuma,vaultwarden,portainer,coolify,plausible,wireguard,nginx-proxy-manager,homelab,vps,bash,devops
```
