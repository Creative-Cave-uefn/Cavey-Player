package main
import(
 "context"
 "encoding/base64"
 "errors"
 "io"
 "os"
 "github.com/jackc/pgx/v5"
 "cavey/server/cryptoformat"
)
func initSecurityMode(ctx context.Context,tx pgx.Tx,strict bool)error{
 var old bool
 e:=tx.QueryRow(ctx,"SELECT e2ee_required FROM cavey_security_mode WHERE id=1").Scan(&old)
 if e==nil{if old!=strict{return errors.New("security mode is immutable; use a fresh database and storage")};return nil}
 if !errors.Is(e,pgx.ErrNoRows){return e}
 if strict{var dirty bool;if e=tx.QueryRow(ctx,"SELECT EXISTS(SELECT 1 FROM cavey_library WHERE revision<>0 UNION ALL SELECT 1 FROM cavey_objects UNION ALL SELECT 1 FROM cavey_uploads)").Scan(&dirty);e!=nil{return e};if dirty{return errors.New("strict mode requires fresh data and a new media directory")}}
 _,e=tx.Exec(ctx,"INSERT INTO cavey_security_mode VALUES(1,$1)",strict);return e
}
func encryptedMeta(m doc,track bool)bool{
 if m["e2ee"]!=true{return false}
 if !track{return len(m)==1}
 if len(m)!=2{return false}
 raw,e:=base64.StdEncoding.DecodeString(str(m["e2eeTrack"]));if e!=nil||len(raw)>65536||len(raw)<cryptoformat.V2HeaderSize{return false}
 _,e=cryptoformat.ParseV2Header(raw[:cryptoformat.V2HeaderSize],int64(len(raw)));return e==nil
}
func readV2Header(path string,size int64)(cryptoformat.V2Header,error){
 f,e:=os.Open(path);if e!=nil{return cryptoformat.V2Header{},e};defer f.Close()
 raw:=make([]byte,cryptoformat.V2HeaderSize);if _,e=io.ReadFull(f,raw);e!=nil{return cryptoformat.V2Header{},e}
 return cryptoformat.ParseV2Header(raw,size)
}
