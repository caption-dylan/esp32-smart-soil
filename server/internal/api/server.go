package api

import (
	"bytes"
	"context"
	"crypto/ed25519"
	"crypto/rand"
	"crypto/sha256"
	"database/sql"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"net"
	"net/http"
	"net/url"
	"os"
	"strings"
	"sync"
	"time"

	"github.com/caption-dylan/esp32-smart-soil/server/internal/model"
	db "github.com/caption-dylan/esp32-smart-soil/server/internal/repository/sqlite"
)

type problem struct { Status int; Code, Message string }
func fail(status int,code,msg string){panic(problem{status,code,msg})}
func invalid(msg string){fail(400,"INVALID_ARGUMENT",msg)}
func forbidden(){fail(403,"FORBIDDEN","Access denied")}
func conflict(msg string){fail(409,"RESOURCE_CONFLICT",msg)}
func check(e error){if e!=nil{panic(e)}}
func get[T any](q db.Query,t,id string)T{
	v,e:=db.Get[T](q,t,id);if db.Missing(e){fail(404,"NOT_FOUND","Resource not found")};check(e);return v
}
func list[T any](q db.Query,t string,parent *string)[]T{v,e:=db.List[T](q,t,parent);check(e);return v}
func save(q db.Query,t,id,parent string,v any){check(db.Put(q,t,id,parent,v))}
func now()time.Time{return time.Now().UTC()}
func secret()string{var b [32]byte;_,e:=rand.Read(b[:]);check(e);return base64.RawURLEncoding.EncodeToString(b[:])}
func digest(s string)string{b:=sha256.Sum256([]byte(s));return hex.EncodeToString(b[:])}
func key(s string)(ed25519.PublicKey,error){b,e:=base64.RawURLEncoding.DecodeString(s);if e!=nil||len(b)!=ed25519.PublicKeySize{return nil,errors.New("invalid Ed25519 public key")};return ed25519.PublicKey(b),nil}
func verify(pk,msg,sig string)bool{p,e:=key(pk);if e!=nil{return false};b,e:=base64.RawURLEncoding.DecodeString(sig);return e==nil&&ed25519.Verify(p,[]byte(msg),b)}
func raw(v any)json.RawMessage{b,e:=json.Marshal(v);check(e);return b}
func decode(r *http.Request,v any){d:=json.NewDecoder(io.LimitReader(r.Body,65537));d.DisallowUnknownFields();if e:=d.Decode(v);e!=nil{invalid("Invalid JSON body")};if d.Decode(new(any))!=io.EOF{invalid("Unexpected trailing data")}}
func name(s string)string{s=strings.TrimSpace(s);if s==""||len(s)>256{invalid("Invalid name")};return s}
func validID(s string)bool{if len(s)<1||len(s)>128{return false};for _,c:=range s{if !(c>='a'&&c<='z'||c>='A'&&c<='Z'||c>='0'&&c<='9'||c=='-'||c=='_'){return false}};return true}
func bearer(r *http.Request)string{a,b,ok:=strings.Cut(r.Header.Get("Authorization")," ");if !ok||!strings.EqualFold(a,"Bearer")||len(b)<32||len(b)>128{fail(401,"UNAUTHORIZED","Bearer token required")};return b}

type Server struct {
	store *db.Store
	mux *http.ServeMux
	mu sync.Mutex
	enrollment map[string]model.Enrollment
	publicURL string
	devices map[string]*peer
	clients map[*peer]string
	limits map[string]rate
	ctx context.Context
	cancel context.CancelFunc
}
type rate struct { Start time.Time; Count int }
type request struct { r *http.Request; q *sql.Tx; owner string; after []func() }
type result struct { Status int; Data any }
type endpoint func(*request)result
func ok(v any)result{return result{200,v}}
func created(v any)result{return result{201,v}}
func accepted(v any)result{return result{202,v}}
func New(store *db.Store,enrollmentPath,publicURL string)(*Server,error){
	if publicURL!=""{u,e:=url.Parse(publicURL);if e!=nil||u.Scheme!="https"||u.Host==""||u.User!=nil||u.RawQuery!=""||u.Fragment!=""||u.ForceQuery||strings.Contains(publicURL,"#")||(u.EscapedPath()!=""&&u.EscapedPath()!="/"&&u.EscapedPath()!="/soil"&&u.EscapedPath()!="/soil/"){return nil,errors.New("SMART_HOME_PUBLIC_URL must be an HTTPS origin or /soil base URL")}}
	ctx,cancel:=context.WithCancel(context.Background())
	s:=&Server{store:store,mux:http.NewServeMux(),enrollment:map[string]model.Enrollment{},publicURL:strings.TrimRight(publicURL,"/"),devices:map[string]*peer{},clients:map[*peer]string{},limits:map[string]rate{},ctx:ctx,cancel:cancel}
	if enrollmentPath!=""{b,e:=os.ReadFile(enrollmentPath);if e!=nil{cancel();return nil,e};var entries []model.Enrollment;if e=json.Unmarshal(b,&entries);e!=nil{cancel();return nil,e};for _,v:=range entries{_,e:=key(v.PublicKey);h,he:=hex.DecodeString(v.OwnershipHash);if !validID(v.HardwareID)||e!=nil||he!=nil||len(h)!=32||s.enrollment[v.HardwareID].HardwareID!=""{cancel();return nil,errors.New("invalid or duplicate device enrollment")};s.enrollment[v.HardwareID]=v}}
	states,e:=db.List[model.DeviceState](store.DB,"device_states",nil);if e!=nil{cancel();return nil,e}
	for _,st:=range states{st.Online=false;if e=db.Put(store.DB,"device_states",st.DeviceID,st.DeviceID,st);e!=nil{cancel();return nil,e}}
	s.routes()
	go s.sweepLoop()
	return s,nil
}
func(s *Server)Close(){s.cancel();s.mu.Lock();defer s.mu.Unlock();for _,p:=range s.devices{p.cancel()};for p:=range s.clients{p.cancel()}}
func(s *Server)ServeHTTP(w http.ResponseWriter,r *http.Request){w.Header().Set("Cache-Control","no-store");w.Header().Set("X-Content-Type-Options","nosniff");s.mux.ServeHTTP(w,r)}
func respond(w http.ResponseWriter,status int,code,msg string,data any){
	w.Header().Set("Content-Type","application/json");w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(map[string]any{"code":code,"message":msg,"data":data,"requestId":secret(),"timestamp":now()})
}
func handleHTTPPanic(w http.ResponseWriter, route string, v any) {
	if p,ok:=v.(problem);ok{
		slog.Warn("api request rejected","route",route,"status",p.Status,"code",p.Code)
		respond(w,p.Status,p.Code,p.Message,nil)
	}else{
		slog.Error("api request failed","route",route,"error",fmt.Sprint(v))
		respond(w,500,"STORAGE_ERROR","Internal service error",nil)
	}
}
func recoverHTTP(w http.ResponseWriter){
	if v:=recover();v!=nil{handleHTTPPanic(w,"",v)}
}
func recoverHTTPRoute(w http.ResponseWriter, route string){
	if v:=recover();v!=nil{handleHTTPPanic(w,route,v)}
}
func(s *Server)limit(r *http.Request){
	ip,_,e:=net.SplitHostPort(r.RemoteAddr);if e!=nil{ip=r.RemoteAddr}
	if len(s.limits)>4096 {for k,v:=range s.limits{if time.Since(v.Start)>time.Minute{delete(s.limits,k)}};if len(s.limits)>4096{fail(429,"RATE_LIMITED","Try again later")}}
	v:=s.limits[ip];if time.Since(v.Start)>=time.Minute{v=rate{Start:now()}};v.Count++;s.limits[ip]=v
	if v.Count>240{fail(429,"RATE_LIMITED","Try again later")}
}
func(s *Server)route(pattern string,auth bool,fn endpoint){
	s.mux.HandleFunc(pattern,func(w http.ResponseWriter,r *http.Request){
		defer recoverHTTPRoute(w,pattern)
		body,e:=io.ReadAll(http.MaxBytesReader(w,r.Body,65536));if e!=nil{invalid("Request body exceeds limit or cannot be read")}
		r.Body=io.NopCloser(bytes.NewReader(body))
		res:=func()result{
			s.mu.Lock();defer s.mu.Unlock()
			s.limit(r)
			tx,e:=s.store.DB.BeginTx(r.Context(),nil);check(e);defer tx.Rollback()
			req:=&request{r:r,q:tx}
			if auth{req.owner=s.authenticate(tx,bearer(r))}
			res:=fn(req)
			check(tx.Commit())
			for _,f:=range req.after{f()}
			return res
		}()
		respond(w,res.Status,"OK","",res.Data)
	})
}
func(s *Server)authenticate(q db.Query,token string)string{
	v,e:=db.Get[model.Session](q,"auth_sessions",digest(token))
	if db.Missing(e){fail(401,"UNAUTHORIZED","Invalid access token")};check(e)
	if !now().Before(v.AccessExpires){fail(401,"UNAUTHORIZED","Access token expired")}
	return v.InstallationID
}
func(q *request)home(id string)model.Home{v:=get[model.Home](q.q,"homes",id);if v.OwnerID!=q.owner{forbidden()};return v}
func(q *request)room(id string)model.Room{v:=get[model.Room](q.q,"rooms",id);q.home(v.HomeID);return v}
func(q *request)device(id string)model.Device{v:=get[model.Device](q.q,"devices",id);q.home(v.HomeID);return v}
func(q *request)command(id string)model.Command{v:=get[model.Command](q.q,"device_commands",id);q.device(v.DeviceID);return v}
func(q *request)validateRoom(home string,room *string){if room!=nil&&q.room(*room).HomeID!=home{invalid("Room does not belong to home")}}
func(q *request)id()string{return q.r.PathValue("id")}
func(s *Server)routes(){
	s.mux.HandleFunc("GET /healthz",func(w http.ResponseWriter,r *http.Request){respond(w,200,"OK","",map[string]bool{"healthy":true})})
	s.authRoutes()
	s.homeRoutes()
	s.deviceRoutes()
	s.firmwareRoutes()
	s.automationRoutes()
	s.provisionRoutes()
	s.mux.HandleFunc("GET /api/v1/ws/device",s.deviceSocket)
	s.mux.HandleFunc("GET /api/v1/ws/client",s.clientSocket)
}
