'use strict';

require('dotenv').config();
const { Pool } = require('pg');

const pool = new Pool({
  host:     process.env.DB_HOST,
  port:     process.env.DB_PORT,
  database: process.env.DB_NAME,
  user:     process.env.DB_USER,
  password: process.env.DB_PASSWORD,
  ssl:      { rejectUnauthorized: false },
});

async function seed() {
  try {
    // Create the instances table
    await pool.query(`
      CREATE TABLE IF NOT EXISTS instances (
        id          SERIAL PRIMARY KEY,
        instance_id VARCHAR(50)  NOT NULL,
        name        VARCHAR(100) NOT NULL,
        region      VARCHAR(50)  NOT NULL,
        environment VARCHAR(20)  NOT NULL,
        created_at  TIMESTAMP    DEFAULT NOW()
      )
    `);
    console.log('Table created');

    // Insert some sample rows
    await pool.query(`
      INSERT INTO instances (instance_id, name, region, environment)
      VALUES
        ('i-0abc123', 'app-server-1', 'eu-north-1', 'demo'),
        ('i-0def456', 'app-server-2', 'eu-north-1', 'demo'),
        ('i-0ghi789', 'app-server-3', 'eu-north-1', 'demo')
      ON CONFLICT DO NOTHING
    `);
    console.log('Sample data inserted');

  } catch (err) {
    console.error('Seed failed:', err.message);
  } finally {
    await pool.end();
  }
}

seed();