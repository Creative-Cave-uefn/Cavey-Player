package main
import "testing"
func TestWithinQuota(t *testing.T){
 for _,c:=range []struct{l,u,r,e int64;ok bool}{
  {0,99,99,99,true},{100,30,40,30,true},{100,30,40,31,false},
  {100,101,0,0,false},{100,90,11,0,false},{0,-1,0,0,false},
  {9223372036854775807,9223372036854775806,1,1,false},
 }{if withinQuota(c.l,c.u,c.r,c.e)!=c.ok{t.Fatalf("quota %+v",c)}}
}
