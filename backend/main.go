package main

import (
	"context"
	"encoding/json"
	"fmt"
	"log"
	"time"

	"github.com/brianvoe/gofakeit/v6"
	"github.com/gofiber/fiber/v2"
	"github.com/gofiber/fiber/v2/middleware/cors"
	"github.com/redis/go-redis/v9"
	"gorm.io/driver/mysql"
	"gorm.io/gorm"
	"gorm.io/gorm/logger"
)

type Product struct {
	ID          uint      `gorm:"primarykey" json:"id"`
	Name        string    `json:"name"`
	Description string    `json:"description"`
	Price       float64   `json:"price"`
	Category    string    `json:"category"`
	CreatedAt   time.Time `json:"created_at"`
	UpdatedAt   time.Time `json:"updated_at"`
}

var (
	db  *gorm.DB
	rdb *redis.Client
	ctx = context.Background()
)

func initDB() {
	dsn := "user:password@tcp(127.0.0.1:3306)/cache_demo?charset=utf8mb4&parseTime=True&loc=Local"
	var err error
	db, err = gorm.Open(mysql.Open(dsn), &gorm.Config{
		Logger: logger.Default.LogMode(logger.Error),
	})
	if err != nil {
		log.Fatal("Failed to connect to database: ", err)
	}
	db.AutoMigrate(&Product{})
	fmt.Println("Database connected!")
}

func initRedis() {
	rdb = redis.NewClient(&redis.Options{
		Addr:     "localhost:6379",
		Password: "",
		DB:       0,
	})
	_, err := rdb.Ping(ctx).Result()
	if err != nil {
		log.Fatal("Failed to connect to Redis: ", err)
	}
	fmt.Println("Redis connected!")
}

func main() {
	initDB()
	initRedis()

	app := fiber.New()
	app.Use(cors.New(cors.Config{
		ExposeHeaders: "ETag",
	}))

	// Endpoint to seed data
	app.Post("/seed", func(c *fiber.Ctx) error {
		var count int64
		db.Model(&Product{}).Count(&count)
		if count > 0 {
			return c.JSON(fiber.Map{"message": "Database already has data"})
		}

		products := []Product{}
		for i := 0; i < 5000; i++ {
			products = append(products, Product{
				Name:        gofakeit.ProductName(),
				Description: gofakeit.ProductDescription(),
				Price:       gofakeit.Price(10, 1000),
				Category:    gofakeit.ProductCategory(),
			})
		}

		db.CreateInBatches(products, 500)
		return c.JSON(fiber.Map{"message": "Seeded 5000 products"})
	})

	// Endpoint without cache (DB Only)
	app.Get("/products/db", func(c *fiber.Ctx) error {
		start := time.Now()
		var products []Product
		db.Order("id desc").Find(&products)

		duration := time.Since(start).Milliseconds()
		return c.JSON(fiber.Map{
			"source":  "database",
			"time_ms": duration,
			"count":   len(products),
			"data":    products,
		})
	})

	// Endpoint with HTTP Cache (Client-side cache)
	// Demonstrating both Expiration (max-age) and Validation (ETag & Last-Modified)
	app.Get("/products/http-cache", func(c *fiber.Ctx) error {
		start := time.Now()

		// 1. Get metadata for validation
		var count int64
		db.Model(&Product{}).Count(&count)

		var latestProduct Product
		db.Order("updated_at desc").First(&latestProduct)
		lastModified := latestProduct.UpdatedAt.UTC()
		lastModifiedStr := lastModified.Format(time.RFC1123)

		eTag := fmt.Sprintf(`W/"%d-products"`, count)

		// 2. Set Expiration Header
		// max-age=60 means client should not ask server again for 60 seconds (Expiration).
		// must-revalidate means if expired, client MUST validate with server before using cache.
		c.Set("Cache-Control", "public, max-age=60, must-revalidate")

		// 3. Set Validation Headers
		c.Set("ETag", eTag)
		c.Set("Last-Modified", lastModifiedStr)

		// 4. Check Validation from Client Request
		clientETag := c.Get("If-None-Match")
		clientIfModifiedSince := c.Get("If-Modified-Since")

		isNotModified := false

		// Validate using ETag (Content-based)
		if clientETag == eTag {
			isNotModified = true
		} else if clientIfModifiedSince != "" {
			// Validate using Last-Modified (Time-based)
			if parsedTime, err := time.Parse(time.RFC1123, clientIfModifiedSince); err == nil {
				if !lastModified.After(parsedTime) {
					isNotModified = true
				}
			}
		}

		if isNotModified {
			// Server says: Cache is still valid! No need to send data.
			return c.SendStatus(fiber.StatusNotModified)
		}

		// 5. If cache is invalid or client didn't send validation headers, fetch full data
		var products []Product
		db.Order("id desc").Find(&products)

		duration := time.Since(start).Milliseconds()
		return c.JSON(fiber.Map{
			"source":  "database_with_http_cache (full download)",
			"time_ms": duration,
			"count":   len(products),
			"data":    products,
		})
	})

	app.Delete("/products/http-cache", func(c *fiber.Ctx) error {
		// HTTP cache is client-side, we can't forcefully clear it from server,
		// but we can return a message to instruct client to drop their token.
		return c.JSON(fiber.Map{"message": "Please clear cache from client side"})
	})

	// Endpoint with REDIS cache
	app.Get("/products/redis-cache", func(c *fiber.Ctx) error {
		start := time.Now()
		cacheKey := "products:all"

		val, err := rdb.Get(ctx, cacheKey).Result()
		if err == nil {
			var products []Product
			json.Unmarshal([]byte(val), &products)

			duration := time.Since(start).Milliseconds()
			return c.JSON(fiber.Map{
				"source":  "redis_cache",
				"time_ms": duration,
				"count":   len(products),
				"data":    products,
			})
		} else if err != redis.Nil {
			return c.Status(500).JSON(fiber.Map{"error": err.Error()})
		}

		var products []Product
		db.Order("id desc").Find(&products)

		bytes, _ := json.Marshal(products)
		rdb.Set(ctx, cacheKey, bytes, 5*time.Minute)

		duration := time.Since(start).Milliseconds()
		return c.JSON(fiber.Map{
			"source":  "database_and_cached_to_redis",
			"time_ms": duration,
			"count":   len(products),
			"data":    products,
		})
	})

	app.Delete("/products/redis-cache", func(c *fiber.Ctx) error {
		rdb.Del(ctx, "products:all")
		return c.JSON(fiber.Map{"message": "Cache cleared"})
	})

	fmt.Println("Starting server with combined HTTP and Redis caches on port 3000...")
	log.Fatal(app.Listen(":3000"))
}
