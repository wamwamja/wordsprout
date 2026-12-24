package main

import (
	"net"
	"strconv"
	"strings"

	"golang.org/x/net/dns/dnsmessage"
)

const mdnsTTL = 120
const mdnsUnicast = 0x8000

type syncAnnouncement struct {
	records [4]dnsmessage.Resource
}

func newSyncAnnouncement(ip net.IP, port uint16, serverID string) syncAnnouncement {
	label := "wordsprout-" + serverID[:8]
	service := dnsmessage.MustNewName(dnsServiceType + ".")
	instance := dnsmessage.MustNewName(label + "." + service.String())
	host := dnsmessage.MustNewName(label + ".local.")
	record := func(name dnsmessage.Name, body dnsmessage.ResourceBody, unique bool) dnsmessage.Resource {
		class := dnsmessage.ClassINET
		if unique {
			class |= mdnsUnicast // cache-flush in resource records
		}
		return dnsmessage.Resource{Header: dnsmessage.ResourceHeader{Name: name, Class: class, TTL: mdnsTTL}, Body: body}
	}
	return syncAnnouncement{records: [4]dnsmessage.Resource{
		record(service, &dnsmessage.PTRResource{PTR: instance}, false),
		record(instance, &dnsmessage.SRVResource{Port: port, Target: host}, true),
		record(instance, &dnsmessage.TXTResource{TXT: []string{
			"proto=" + strconv.Itoa(protocol), "server_id=" + serverID,
			"ipv4=" + ip.String(), "port=" + strconv.Itoa(int(port)),
		}}, true),
		record(host, &dnsmessage.AResource{A: [4]byte(ip.To4())}, true),
	}}
}

func (s syncAnnouncement) announcement(goodbye bool) dnsmessage.Message {
	msg := dnsmessage.Message{Header: dnsmessage.Header{Response: true, Authoritative: true}}
	for _, record := range s.records {
		if goodbye {
			record.Header.TTL = 0
		}
		msg.Answers = append(msg.Answers, record)
	}
	return msg
}

// The subnet fallback answers only a single DNS-SD browse question for WordSprout.
func (s syncAnnouncement) broadcastResponse(query dnsmessage.Message) dnsmessage.Message {
	if query.ID == 0 || len(query.Questions) != 1 {
		return dnsmessage.Message{}
	}
	q := query.Questions[0]
	if q.Type != dnsmessage.TypePTR || q.Class != dnsmessage.ClassINET ||
		!strings.EqualFold(q.Name.String(), s.records[0].Header.Name.String()) {
		return dnsmessage.Message{}
	}
	response, _ := s.response(query, true)
	return response
}

func (s syncAnnouncement) response(query dnsmessage.Message, legacy bool) (dnsmessage.Message, bool) {
	msg := dnsmessage.Message{Header: dnsmessage.Header{Response: true, Authoritative: true}}
	if query.Response || query.OpCode != 0 {
		return msg, false
	}
	if legacy {
		msg.ID = query.ID
		msg.Questions = query.Questions
	}
	requested := [4]bool{}
	unicast := true
	types := [4]dnsmessage.Type{dnsmessage.TypePTR, dnsmessage.TypeSRV, dnsmessage.TypeTXT, dnsmessage.TypeA}
	for _, q := range query.Questions {
		class := q.Class &^ mdnsUnicast
		if class != dnsmessage.ClassINET && class != dnsmessage.ClassANY {
			continue
		}
		for i, record := range s.records {
			if strings.EqualFold(q.Name.String(), record.Header.Name.String()) &&
				(q.Type == types[i] || q.Type == dnsmessage.TypeALL) {
				requested[i] = true
				unicast = unicast && q.Class&mdnsUnicast != 0
			}
		}
	}
	for i, record := range s.records {
		if legacy {
			record.Header.Class = dnsmessage.ClassINET
			record.Header.TTL = 10
		}
		if requested[i] {
			msg.Answers = append(msg.Answers, record)
		} else if (requested[0] || requested[1] || requested[2]) && i > 0 {
			msg.Additionals = append(msg.Additionals, record)
		}
	}
	return msg, legacy || unicast
}
