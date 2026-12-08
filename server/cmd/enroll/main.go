package main

import (
	"crypto/rand"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"flag"
	"fmt"
	"log"
	"os"

	"github.com/caption-dylan/esp32-smart-soil/server/internal/model"
)

func validHardwareID(id string)bool{
	if id==""||len(id)>128{return false}
	for _,c:=range id{if !(c>='a'&&c<='z'||c>='A'&&c<='Z'||c>='0'&&c<='9'||c=='-'||c=='_'){return false}}
	return true
}
func writeNew(path string,v any){
	b,e:=json.MarshalIndent(v,"","  ");if e!=nil{log.Fatal(e)}
	writeTextNew(path,append(b,'\n'))
}
func writeTextNew(path string,b []byte){
	f,e:=os.OpenFile(path,os.O_WRONLY|os.O_CREATE|os.O_EXCL,0600);if e!=nil{log.Fatal(e)}
	if _,e=f.Write(b);e!=nil{f.Close();log.Fatal(e)};if e=f.Close();e!=nil{log.Fatal(e)}
}
func main(){
	id:=flag.String("id","","Hardware ID reported by GET /local/v1/info")
	out:=flag.String("out","enrollment.json","Server enrollment file")
	device:=flag.String("device","device-private.json","Private provisioning material")
	header:=flag.String("header","../include/device_secrets.h","Generated private ESP8266 firmware secret header")
	flag.Parse()
	if !validHardwareID(*id){log.Fatal("invalid hardware ID")}
	var secret,ownership [32]byte
	if _,e:=rand.Read(secret[:]);e!=nil{log.Fatal(e)}
	if _,e:=rand.Read(ownership[:]);e!=nil{log.Fatal(e)}
	deviceSecret:=hex.EncodeToString(secret[:])
	ownershipProof:=hex.EncodeToString(ownership[:])
	hash:=sha256.Sum256([]byte(ownershipProof))
	writeNew(*device,map[string]string{"hardwareId":*id,"deviceSecret":deviceSecret,"ownershipProof":ownershipProof})
	writeNew(*out,[]model.Enrollment{{HardwareID:*id,DeviceSecret:deviceSecret,OwnershipHash:hex.EncodeToString(hash[:])}})
	if *header!=""{
		content:=fmt.Sprintf("#ifndef SMART_SOIL_DEVICE_SECRETS_H\n#define SMART_SOIL_DEVICE_SECRETS_H\n#define SMART_SOIL_DEVICE_SECRET_HEX \"%s\"\n#define SMART_SOIL_OWNERSHIP_PROOF \"%s\"\n#endif\n",deviceSecret,ownershipProof)
		writeTextNew(*header,[]byte(content))
	}
	fmt.Println("Created device HMAC secret, ownership proof, server enrollment and firmware header.")
	fmt.Println("Keep device-private.json and include/device_secrets.h outside version control.")
}
