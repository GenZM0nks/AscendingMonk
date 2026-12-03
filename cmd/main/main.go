package main

import (
	"log"
	"net/http"
	"os"

	"github.com/GenZM0nks/AscendingMonk/internal/database"
	"github.com/GenZM0nks/AscendingMonk/internal/handlers"
)

// @title           AscendingMonkAPI
// @version         1.0
// @description     This is a Go rewrite of whoknows.
// @termsOfService  http://swagger.io/terms/

// @contact.name   API Support
// @contact.url    https://github.com/GenZM0nks/AscendingMonk
// @contact.email  apisupport@genzmonks.com

// @license.name  Apache 2.0
// @license.url   http://www.apache.org/licenses/LICENSE-2.0.html

// @host      20.251.205.81:8080
// @BasePath  /
func main() {
	router := http.NewServeMux()

	err := database.Connect()
	if err != nil {
		log.Fatalf("Failed to connect to database: %v", err)
	}

	defer func() {
		if closeErr := database.Close(); closeErr != nil {
			log.Print("Failed to close database connection")
		}
	}()

	addr := ":" + os.Getenv("PORT")

	if addr == ":" {
		addr = ":8080"
	}

	router.HandleFunc("GET /about", handlers.About)
	router.HandleFunc("GET /login", handlers.ServeLoginPage)
	router.HandleFunc("POST /login", handlers.Login)
	router.HandleFunc("POST /api/login", handlers.LoginAPI)
	router.HandleFunc("POST /api/register", handlers.RegisterAPI)
	router.HandleFunc("GET /", handlers.Search)
	router.HandleFunc("GET /api/search", handlers.APISearch)
	router.HandleFunc("GET /weather", handlers.Weather)
	router.HandleFunc("GET /api/weather", handlers.APIWeather)
	router.HandleFunc("GET /register", handlers.Register)
	router.HandleFunc("POST /register", handlers.RegisterPost)
	router.HandleFunc("GET /api/logout", handlers.APILogout)
	router.HandleFunc("GET /users/{username}/change-password", handlers.PasswordChange)
	router.HandleFunc("POST /users/{username}/change-password", handlers.PasswordChangePost)

	staticFiles := http.FileServer(http.Dir("web/static"))
	router.Handle("GET /static/", http.StripPrefix("/static/", staticFiles))

	log.Printf("Server listening on http://localhost:%s\n", addr)

	serverError := http.ListenAndServe(addr, router)
	if serverError != nil {
		log.Fatal(serverError)
	}
}
