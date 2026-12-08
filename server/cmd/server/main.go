package main

import (
	"context"
	"log/slog"
	"net/http"
	"os"
	"os/signal"
	"syscall"
	"time"

	"github.com/caption-dylan/esp32-smart-soil/server/internal/api"
	"github.com/caption-dylan/esp32-smart-soil/server/internal/repository/sqlite"
)

func env(key,fallback string)string{if v:=os.Getenv(key);v!=""{return v};return fallback}
func main(){
	path:=env("SMART_HOME_DB","data/smart-home.sqlite3")
	if e:=os.MkdirAll("data",0700);e!=nil{slog.Error("data directory","error",e);os.Exit(1)}
	store,e:=sqlite.Open(path);if e!=nil{slog.Error("database","error",e);os.Exit(1)}
	defer store.DB.Close()
	s,e:=api.New(store,os.Getenv("SMART_HOME_ENROLLMENT"),os.Getenv("SMART_HOME_PUBLIC_URL"));if e!=nil{slog.Error("configuration","error",e);os.Exit(1)}
	defer s.Close()
	server:=&http.Server{Addr:env("SMART_HOME_ADDR","127.0.0.1:8766"),Handler:s,ReadHeaderTimeout:5*time.Second,ReadTimeout:15*time.Second,WriteTimeout:30*time.Second,IdleTimeout:60*time.Second,MaxHeaderBytes:16384}
	ctx,stop:=signal.NotifyContext(context.Background(),os.Interrupt,syscall.SIGTERM);defer stop()
	go func(){<-ctx.Done();s.Close();shutdown,cancel:=context.WithTimeout(context.Background(),5*time.Second);defer cancel();_ = server.Shutdown(shutdown)}()
	slog.Info("smart home server","addr",server.Addr)
	if e=server.ListenAndServe();e!=nil&&e!=http.ErrServerClosed{slog.Error("serve","error",e);os.Exit(1)}
}
