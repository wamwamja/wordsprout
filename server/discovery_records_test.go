package main

import (
	"net"
	"testing"

	"golang.org/x/net/dns/dnsmessage"
)

func TestSyncAnnouncementIncludesIPv4(t *testing.T) {
	zone := newSyncAnnouncement(net.IPv4(192, 0, 2, 7), 47840, "12345678-test-server")
	question := dnsmessage.Question{Name: dnsmessage.MustNewName(dnsServiceType + "."), Type: dnsmessage.TypePTR, Class: dnsmessage.ClassINET}
	response, unicast := zone.response(dnsmessage.Message{Questions: []dnsmessage.Question{question}}, false)
	packet, err := response.Pack()
	if err != nil {
		t.Fatal(err)
	}
	var decoded dnsmessage.Message
	if err := decoded.Unpack(packet); err != nil {
		t.Fatal(err)
	}
	if !decoded.Response || !decoded.Authoritative || unicast || len(decoded.Answers) != 1 || len(decoded.Additionals) != 3 {
		t.Fatalf("invalid browse reply: %+v, unicast=%t", decoded, unicast)
	}
	ptr := decoded.Answers[0].Body.(*dnsmessage.PTRResource)
	srv := decoded.Additionals[0].Body.(*dnsmessage.SRVResource)
	address := decoded.Additionals[2]
	if ptr.PTR != decoded.Additionals[0].Header.Name || srv.Target != address.Header.Name || srv.Port != 47840 {
		t.Fatalf("inconsistent service records: %+v", decoded)
	}
	if got := address.Body.(*dnsmessage.AResource).A; got != [4]byte{192, 0, 2, 7} {
		t.Fatalf("wrong IPv4 address: %v", got)
	}
	fallback := zone.broadcastResponse(dnsmessage.Message{
		Header: dnsmessage.Header{ID: 417}, Questions: []dnsmessage.Question{question},
	})
	if fallback.ID != 417 || len(fallback.Questions) != 1 || fallback.Questions[0] != question || len(fallback.Answers) != 1 || len(fallback.Additionals) != 3 {
		t.Fatalf("invalid broadcast fallback reply: %+v", fallback)
	}
	for _, record := range fallback.Additionals {
		if record.Header.Class != dnsmessage.ClassINET || record.Header.TTL != 10 {
			t.Fatalf("unexpected unicast record: %+v", record)
		}
	}
	question.Name = dnsmessage.MustNewName("_unrelated._tcp.local.")
	if reply, _ := zone.response(dnsmessage.Message{Questions: []dnsmessage.Question{question}}, false); len(reply.Answers) != 0 {
		t.Fatalf("answered an unrelated service: %+v", reply)
	}
	if reply := zone.broadcastResponse(dnsmessage.Message{Header: dnsmessage.Header{ID: 417}, Questions: []dnsmessage.Question{question}}); len(reply.Answers) != 0 {
		t.Fatalf("answered unrelated subnet discovery: %+v", reply)
	}
	for _, record := range zone.announcement(true).Answers {
		if record.Header.TTL != 0 {
			t.Fatalf("goodbye record still has a positive TTL: %+v", record)
		}
	}
}
