package main

import (
	"crypto/ed25519"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"flag"
	"fmt"
	"log"
	"os"
	"strings"

	"github.com/caption-dylan/esp32-smart-soil/server/internal/model"
)

func writeNew(path string,v any){
	b,e:=json.MarshalIndent(v,"","  ");if e!=nil{log.Fatal(e)}
	f,e:=os.OpenFile(path,os.O_WRONLY|os.O_CREATE|os.O_EXCL,0600);if e!=nil{log.Fatal(e)}
	if _,e=f.Write(append(b,'\n'));e!=nil{f.Close();log.Fatal(e)};if e=f.Close();e!=nil{log.Fatal(e)}
}
func main(){
	id:=flag.String("id","","Hardware ID");out:=flag.String("out","enrollment.json","Server enrollment file");device:=flag.String("device","device-private.json","Private device material");flag.Parse()
	if *id==""||len(*id)>128||strings.Trim(*id,"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_")!=""{log.Fatal("invalid hardware ID")}
	pub,priv,e:=ed25519.GenerateKey(rand.Reader);if e!=nil{log.Fatal(e)}
	var b [32]byte;if _,e=rand.Read(b[:]);e!=nil{log.Fatal(e)}
	ownership:=base64.RawURLEncoding.EncodeToString(b[:]);hash:=sha256.Sum256([]byte(ownership))
	pk:=base64.RawURLEncoding.EncodeToString(pub)
	writeNew(*device,map[string]string{"hardwareId":*id,"publicKey":pk,"privateSeed":base64.RawURLEncoding.EncodeToString(priv.Seed()),"ownershipProof":ownership})
	writeNew(*out,[]model.Enrollment{{HardwareID:*id,PublicKey:pk,OwnershipHash:hex.EncodeToString(hash[:])}})
	fmt.Println("Created private device material and server enrollment. Keep private material outside version control.")
}
