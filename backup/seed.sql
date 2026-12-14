-- Synthetic data only (no real users). Mirrors the shape of the production v2 tables.
CREATE DATABASE IF NOT EXISTS pwnable;
USE pwnable;

CREATE TABLE users (
  id INT PRIMARY KEY AUTO_INCREMENT,
  username VARCHAR(64) NOT NULL UNIQUE,
  created_at DATETIME NOT NULL
);
CREATE TABLE tasks (
  id INT PRIMARY KEY,
  name VARCHAR(64) NOT NULL,
  point INT NOT NULL
);
CREATE TABLE solved_logs (
  id INT PRIMARY KEY AUTO_INCREMENT,
  user_id INT NOT NULL,
  task_id INT NOT NULL,
  solved_at DATETIME NOT NULL,
  UNIQUE KEY uq_user_task (user_id, task_id)
);
CREATE TABLE logs (
  id INT PRIMARY KEY AUTO_INCREMENT,
  msg VARCHAR(128) NOT NULL,
  created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP
);

SET SESSION cte_max_recursion_depth = 10000;
INSERT INTO users (username, created_at)
  WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 5000)
  SELECT CONCAT('player', i), '2020-01-01' + INTERVAL i HOUR FROM n;
INSERT INTO tasks (id, name, point)
  WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 59)
  SELECT 10000 + i, CONCAT('task', i), (i % 5 + 1) * 10 FROM n;
INSERT INTO solved_logs (user_id, task_id, solved_at)
  SELECT u.id, t.id, u.created_at + INTERVAL t.id - 10000 DAY
  FROM users u JOIN tasks t ON (u.id * 7 + t.id) % 5 = 0;
