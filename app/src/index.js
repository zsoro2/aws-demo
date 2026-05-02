'use strict';

require('dotenv').config();
const express = require('express');
const { Pool } = require('pg');

const app = express();
const port = process.env.APP_PORT || 3000;

// ----------------------------------------
// Database connection pool
// A pool manages multiple connections to
// the database so we don't open and close
// a new connection on every request.
// The credentials come from the .env file
// locally, and from environment variables
// on the EC2 instance in production.
// ----------------------------------------
const pool = new Pool({
  host:     process.env.DB_HOST,
  port:     process.env.DB_PORT,
  database: process.env.DB_NAME,
  user:     process.env.DB_USER,
  password: process.env.DB_PASSWORD,
  ssl:      { rejectUnauthorized: false },
});

// ----------------------------------------
// Health check endpoint
// The ALB will ping this to check if the
// EC2 instance is alive. If it returns
// anything other than 200, the ALB stops
// sending traffic to that instance.
// ----------------------------------------
app.get('/health', (req, res) => {
  res.status(200).json({ status: 'ok' });
});

// ----------------------------------------
// GET /instances
// Queries the instances table in PostgreSQL
// and returns all rows as JSON.
// This is the only real endpoint of the app.
// ----------------------------------------
app.get('/instances', async (req, res) => {
  try {
    const result = await pool.query(
      'SELECT * FROM instances ORDER BY created_at DESC'
    );
    res.status(200).json(result.rows);
  } catch (err) {
    console.error('Database query failed:', err.message);
    res.status(500).json({ error: 'Failed to fetch instances' + err.message });
  }
});

// ----------------------------------------
// Start the server
// ----------------------------------------
app.listen(port, () => {
  console.log(`metrics-demo app running on port ${port}`);
});