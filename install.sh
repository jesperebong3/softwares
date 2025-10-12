#!/bin/bash

# NexNetwork Combo Stack - Zero Touch Installer
# Hardened Ubuntu 22.04 LTS Server
# IP: 185.44.65.84 | Domain: combo.nexnetwork.co

set -e  # Exit on any error
exec > >(tee -i /var/log/nexnetwork-install.log) 2>&1

export DEBIAN_FRONTEND=noninteractive
export EMAIL="jesper@tacktec.co"
export DOMAIN="combo.nexnetwork.co"
export IP="185.44.65.84"

echo "🚀 Starting NexNetwork Combo Stack Installation..."
echo "📍 Domain: $DOMAIN"
echo "📍 IP: $IP"
echo "📧 Email: $EMAIL"

# System Hardening
hardened_setup() {
    echo "🛡️  Applying System Hardening..."
    
    # Update system
    apt-get update -y
    apt-get upgrade -y
    
    # Install security packages
    apt-get install -y fail2ban ufw unattended-upgrades apt-listchanges
    
    # Configure firewall
    ufw --force reset
    ufw default deny incoming
    ufw default allow outgoing
    ufw allow ssh
    ufw allow 80/tcp
    ufw allow 443/tcp
    ufw allow 5060,5080,7443,8021/tcp  # FusionPBX
    ufw allow 1812,1813/udp  # RADIUS
    ufw --force enable
    
    # SSH hardening
    sed -i 's/#PasswordAuthentication yes/PasswordAuthentication no/' /etc/ssh/sshd_config
    sed -i 's/#PermitRootLogin prohibit-password/PermitRootLogin no/' /etc/ssh/sshd_config
    echo "AllowUsers $(whoami)" >> /etc/ssh/sshd_config
    systemctl restart ssh
}

# Docker Setup
docker_setup() {
    echo "🐳 Installing Docker..."
    curl -fsSL https://get.docker.com -o get-docker.sh
    sh get-docker.sh
    usermod -aG docker $USER
    
    # Install docker-compose
    curl -L "https://github.com/docker/compose/releases/latest/download/docker-compose-$(uname -s)-$(uname -m)" -o /usr/local/bin/docker-compose
    chmod +x /usr/local/bin/docker-compose
}

# Claude Setup
install_claude() {
    echo "🤖 Installing Claude..."
    mkdir -p /opt/claude
    cat > /opt/claude/docker-compose.yml << 'EOF'
version: '3.8'
services:
  claude:
    image: node:18-alpine
    container_name: claude-app
    restart: unless-stopped
    working_dir: /app
    ports:
      - "3000:3000"
    environment:
      - NODE_ENV=production
      - DOMAIN=${DOMAIN}
    volumes:
      - ./app:/app
    command: >
      sh -c "npm init -y &&
             npm install express helmet cors &&
             node -e \"
             const express = require('express');
             const helmet = require('helmet');
             const cors = require('cors');
             const app = express();
             app.use(helmet());
             app.use(cors());
             app.use(express.json());
             app.get('/', (req, res) => res.send('Claude API Running'));
             app.listen(3000, () => console.log('Claude on 3000'));
             \""
EOF
    docker-compose -f /opt/claude/docker-compose.yml up -d
}

# Cursor Setup
install_cursor() {
    echo "⌨️  Installing Cursor..."
    mkdir -p /opt/cursor
    cat > /opt/cursor/docker-compose.yml << 'EOF'
version: '3.8'
services:
  cursor:
    image: code-server:latest
    container_name: cursor-ide
    restart: unless-stopped
    ports:
      - "8080:8080"
    environment:
      - PUID=1000
      - PGID=1000
      - TZ=UTC
      - PASSWORD=SecurePassword123!
    volumes:
      - ./workspace:/home/coder/workspace
      - ./config:/home/coder/.config
EOF
    docker-compose -f /opt/cursor/docker-compose.yml up -d
}

# WiFi Billing Setup
install_billing() {
    echo "📡 Installing WiFi Billing..."
    apt-get install -y mysql-server freeradius freeradius-mysql
    
    # MySQL setup
    mysql -e "CREATE DATABASE radius;"
    mysql -e "CREATE USER 'radius'@'localhost' IDENTIFIED BY 'SecureRadiusPass123!';"
    mysql -e "GRANT ALL ON radius.* TO 'radius'@'localhost';"
    mysql -e "FLUSH PRIVILEGES;"
    
    # Import schema
    curl -s https://raw.githubusercontent.com/FreeRADIUS/freeradius-server/master/raddb/mods-config/sql/main/mysql/schema.sql | mysql radius
    
    # Configure FreeRADIUS
    cat > /etc/freeradius/3.0/sites-available/billing << 'EOF'
server billing {
    listen {
        type = auth
        ipaddr = *
        port = 1812
    }
    listen {
        type = acct
        ipaddr = *
        port = 1813
    }
    authorize {
        sql
        pap
    }
    authenticate {
        Auth-Type PAP {
            pap
        }
    }
    accounting {
        sql
    }
    session {
        sql
    }
    post-auth {
        sql
        Post-Auth-Type REJECT {
            sql
        }
    }
}
EOF
    ln -s /etc/freeradius/3.0/sites-available/billing /etc/freeradius/3.0/sites-enabled/
    systemctl restart freeradius
}

# FusionPBX Setup
install_fusionpbx() {
    echo "📞 Installing FusionPBX..."
    apt-get install -y postgresql postgresql-contrib
    
    # Download and run FusionPBX installer
    wget -O /tmp/fusionpbx-install.sh https://raw.githubusercontent.com/fusionpbx/fusionpbx-install.sh/master/ubuntu/resources/install.sh
    chmod +x /tmp/fusionpbx-install.sh
    
    # Auto-answer installer
    expect << EOF
set timeout 300
spawn /tmp/fusionpbx-install.sh
expect "Press enter to continue."
send "\r"
expect "Do you want to install FusionPBX?"
send "y\r"
expect "Do you want to install the database?"
send "y\r"
expect "Do you want to install the web server?"
send "y\r"
expect "Do you want to install FusionPBX?"
send "y\r"
expect "Do you want to install the firewall?"
send "y\r"
expect "Do you want to install the system settings?"
send "y\r"
expect eof
EOF
}

# Nginx Reverse Proxy
setup_nginx_proxy() {
    echo "🌐 Setting up Nginx Reverse Proxy..."
    apt-get install -y nginx certbot python3-certbot-nginx
    
    cat > /etc/nginx/sites-available/combo << EOF
server {
    listen 80;
    server_name $DOMAIN;
    return 301 https://\$server_name\$request_uri;
}

server {
    listen 443 ssl http2;
    server_name $DOMAIN;
    
    ssl_certificate /etc/letsencrypt/live/$DOMAIN/fullchain.pem;
    ssl_certificate_key /etc/letsencrypt/live/$DOMAIN/privkey.pem;
    
    # Security headers
    add_header X-Frame-Options DENY;
    add_header X-Content-Type-Options nosniff;
    add_header X-XSS-Protection "1; mode=block";
    
    # Claude
    location /claude {
        proxy_pass http://127.0.0.1:3000;
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
    }
    
    # Cursor
    location /cursor {
        proxy_pass http://127.0.0.1:8080;
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        auth_basic "Restricted";
        auth_basic_user_file /etc/nginx/.htpasswd;
    }
    
    # Billing
    location /billing {
        proxy_pass http://127.0.0.1:1812;
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
    }
    
    # FusionPBX
    location / {
        proxy_pass http://127.0.0.1:80;
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
    }
}
EOF
    
    ln -s /etc/nginx/sites-available/combo /etc/nginx/sites-enabled/
    nginx -t && systemctl reload nginx
    
    # Get SSL certificate
    certbot --nginx -d $DOMAIN --non-interactive --agree-tos --email $EMAIL
}

# Final Setup
final_setup() {
    echo "🎯 Finalizing installation..."
    
    # Create startup script
    cat > /etc/systemd/system/nexnetwork-combo.service << EOF
[Unit]
Description=NexNetwork Combo Stack
After=docker.service postgresql.service mysql.service nginx.service

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/bin/bash -c 'docker start \$(docker ps -aq) && systemctl start freeradius nginx postgresql mysql'
ExecStop=/bin/bash -c 'docker stop \$(docker ps -aq)'

[Install]
WantedBy=multi-user.target
EOF

    systemctl daemon-reload
    systemctl enable nexnetwork-combo
    
    # Create status script
    cat > /usr/local/bin/combo-status << 'EOF'
#!/bin/bash
echo "=== NexNetwork Combo Stack Status ==="
echo "Claude: $(curl -s -o /dev/null -w "%{http_code}" http://localhost:3000)"
echo "Cursor: $(curl -s -o /dev/null -w "%{http_code}" http://localhost:8080)"
echo "FusionPBX: $(systemctl is-active freeswitch)"
echo "WiFi Billing: $(systemctl is-active freeradius)"
echo "Nginx: $(systemctl is-active nginx)"
EOF
    chmod +x /usr/local/bin/combo-status
}

# Main execution
main() {
    hardened_setup
    docker_setup
    install_claude
    install_cursor
    install_billing
    install_fusionpbx
    setup_nginx_proxy
    final_setup
    
    echo "✅ Installation Complete!"
    echo "🌐 Access URLs:"
    echo "   Claude: https://$DOMAIN/claude"
    echo "   Cursor: https://$DOMAIN/cursor"
    echo "   Billing: https://$DOMAIN/billing"
    echo "   FusionPBX: https://$DOMAIN"
    echo ""
    echo "📊 Check status: combo-status"
    echo "📋 Logs: /var/log/nexnetwork-install.log"
}

main
