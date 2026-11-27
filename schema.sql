CREATE DATABASE IF NOT EXISTS week5 CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;
USE week5;
CREATE TABLE IF NOT EXISTS messages (
    id BIGINT UNSIGNED NOT NULL AUTO_INCREMENT PRIMARY KEY,
    conversation_id CHAR(64) CHARACTER SET ascii COLLATE ascii_bin NOT NULL,
    role ENUM('user', 'assistant') NOT NULL,
    content TEXT NOT NULL,
    created_at TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,
    INDEX conversation_order (conversation_id, id)
) ENGINE=InnoDB;
