package sqlite

import (
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"strings"
	"time"

	_ "modernc.org/sqlite"
)

// Each domain table stores a versioned JSON record and indexed ownership metadata.
var tables = strings.Fields("installations auth_sessions homes home_members rooms devices device_credentials device_states device_configs device_commands device_history provisioning_sessions automation_rules automation_execution_logs")
type Store struct { DB *sql.DB }
type Query interface {
	Exec(string,...any)(sql.Result,error)
	Query(string,...any)(*sql.Rows,error)
	QueryRow(string,...any)*sql.Row
}
func Open(path string)(*Store,error) {
	db,err:=sql.Open("sqlite",path)
	if err!=nil{return nil,err}
	db.SetMaxOpenConns(1)
	for _,q:=range []string{"PRAGMA journal_mode=WAL","PRAGMA busy_timeout=5000","PRAGMA foreign_keys=ON"} {
		if _,err=db.Exec(q);err!=nil{db.Close();return nil,err}
	}
	tx,err:=db.Begin();if err!=nil{db.Close();return nil,err}
	for _,t:=range tables {
		q:=fmt.Sprintf("CREATE TABLE IF NOT EXISTS %s (id TEXT PRIMARY KEY, parent TEXT NOT NULL, data BLOB NOT NULL, updated INTEGER NOT NULL)",t)
		if _,err=tx.Exec(q);err!=nil{tx.Rollback();db.Close();return nil,err}
		if _,err=tx.Exec(fmt.Sprintf("CREATE INDEX IF NOT EXISTS idx_%s_parent ON %s(parent,updated,id)",t,t));err!=nil{tx.Rollback();db.Close();return nil,err}
	}
	if err=tx.Commit();err!=nil{db.Close();return nil,err}
	return &Store{DB:db},nil
}
func table(t string) string {
	for _,v:=range tables{if t==v{return t}}
	panic("invalid internal table")
}
func Put(q Query,t,id,parent string,v any) error {
	b,e:=json.Marshal(v);if e!=nil{return e}
	_,e=q.Exec("INSERT INTO "+table(t)+" (id,parent,data,updated) VALUES(?,?,?,?) ON CONFLICT(id) DO UPDATE SET parent=excluded.parent,data=excluded.data,updated=excluded.updated",id,parent,b,time.Now().UnixMilli())
	return e
}
func Get[T any](q Query,t,id string)(T,error){
	var v T;var b []byte
	e:=q.QueryRow("SELECT data FROM "+table(t)+" WHERE id=?",id).Scan(&b)
	if e==nil{e=json.Unmarshal(b,&v)}
	return v,e
}
func List[T any](q Query,t string,parent *string)([]T,error){
	items:=[]T{};var rows *sql.Rows;var e error
	if parent==nil{rows,e=q.Query("SELECT data FROM "+table(t)+" ORDER BY id")}else{rows,e=q.Query("SELECT data FROM "+table(t)+" WHERE parent=? ORDER BY id",*parent)}
	if e!=nil{return nil,e};defer rows.Close()
	for rows.Next(){var b []byte;var v T;if e=rows.Scan(&b);e!=nil{return nil,e};if e=json.Unmarshal(b,&v);e!=nil{return nil,e};items=append(items,v)}
	return items,rows.Err()
}
func Delete(q Query,t,id string)error{
	_,e:=q.Exec("DELETE FROM "+table(t)+" WHERE id=?",id);return e
}
func DeleteChildren(q Query,t,parent string)error{
	_,e:=q.Exec("DELETE FROM "+table(t)+" WHERE parent=?",parent);return e
}
func Missing(e error)bool{return errors.Is(e,sql.ErrNoRows)}
