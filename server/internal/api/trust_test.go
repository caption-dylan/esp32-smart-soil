package api

import (
    "crypto/ecdsa"
    "crypto/elliptic"
    "crypto/rand"
    "crypto/x509"
    "encoding/pem"
    "math/big"
    "crypto/x509/pkix"
    "testing"
    "time"
)

func TestValidateTrustBundle(t *testing.T) {
    key,err:=ecdsa.GenerateKey(elliptic.P256(),rand.Reader)
    if err!=nil{t.Fatal(err)}
    root:=&x509.Certificate{
        SerialNumber:big.NewInt(1),Subject:pkix.Name{CommonName:"Test CA"},NotBefore:time.Now().Add(-time.Hour),
        NotAfter:time.Now().Add(24*time.Hour),IsCA:true,BasicConstraintsValid:true,
        KeyUsage:x509.KeyUsageCertSign|x509.KeyUsageCRLSign,
    }
    der,err:=x509.CreateCertificate(rand.Reader,root,root,&key.PublicKey,key)
    if err!=nil{t.Fatal(err)}
    valid:=string(pem.EncodeToMemory(&pem.Block{Type:"CERTIFICATE",Bytes:der}))
    validateTrustBundle(valid)
    validateTrustBundle(valid+"\n")
    invalid:=func(name,data string){
        t.Helper()
        defer func(){if recover()==nil{t.Errorf("%s: expected invalid CA rejected",name)}}()
        validateTrustBundle(data)
    }
    invalid("empty","")
    invalid("malformed","-----BEGIN CERTIFICATE-----\n!!!\n-----END CERTIFICATE-----")
    invalid("too many",valid+valid+valid+valid)
    invalid("oversized",valid+string(make([]byte,3200)))
}
