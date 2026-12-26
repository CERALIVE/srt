#include <functional>
#include <thread>
#include <vector>

#include "gtest/gtest.h"
#include "test_env.h"

#include "srt.h"
#include "api.h"

using namespace srt;
using srt::sync::count_milliseconds;
using srt::sync::seconds_from;
using srt::sync::steady_clock;

namespace {
const int MSG_COUNT = 20;
}

// A connection whose peer has left keeps the data that the application has not
// read yet. How long must depend on time, not on how many other connections
// close meanwhile.
class DepartedPeer: public srt::Test
{
protected:
    SRTSOCKET m_listener = SRT_INVALID_SOCK;
    SRTSOCKET m_accepted = SRT_INVALID_SOCK;
    steady_clock::time_point m_left;
    TestMockCUDT m_mock;

    void setup() override {}

    void teardown() override
    {
        // Not asserted: here the library may have retired this socket by itself.
        srt_close(m_accepted);
        EXPECT_NE(srt_close(m_listener), SRT_ERROR);
    }

    void deliverAndLeave(int latency_ms)
    {
        ASSERT_NE(m_listener = srt_create_socket(), SRT_INVALID_SOCK);
        ASSERT_NE(srt_setsockflag(m_listener, SRTO_RCVLATENCY, &latency_ms, sizeof latency_ms), SRT_ERROR);

        sockaddr_any sa = CreateAddr("127.0.0.1", 0, AF_INET);
        ASSERT_NE(srt_bind(m_listener, sa.get(), sa.size()), SRT_ERROR);
        ASSERT_NE(srt_listen(m_listener, 1), SRT_ERROR);
        int salen = sa.storage_size();
        ASSERT_NE(srt_getsockname(m_listener, sa.get(), &salen), SRT_ERROR);

        MAKE_UNIQUE_SOCK(peer, "peer", srt_create_socket());
        // Makes the close wait until the receiver has confirmed everything.
        const linger lin = {1, 10};
        ASSERT_NE(srt_setsockflag(peer, SRTO_LINGER, &lin, sizeof lin), SRT_ERROR);
        ASSERT_NE(srt_connect(peer, sa.get(), sa.size()), SRT_ERROR) << srt_getlasterror_str();
        ASSERT_NE(m_accepted = srt_accept(m_listener, NULL, NULL), SRT_INVALID_SOCK) << srt_getlasterror_str();

        const bool no = false;
        ASSERT_NE(srt_setsockflag(m_accepted, SRTO_RCVSYN, &no, sizeof no), SRT_ERROR);
        const int eid = srt_epoll_create();
        const int events = SRT_EPOLL_ERR;
        ASSERT_NE(srt_epoll_add_usock(eid, m_accepted, &events), SRT_ERROR);

        for (int i = 0; i < MSG_COUNT; ++i)
            ASSERT_EQ(srt_send(peer, reinterpret_cast<const char*>(&i), sizeof i), int(sizeof i));

        m_left = steady_clock::now();
        peer.close();

        SRT_EPOLL_EVENT broken;
        EXPECT_EQ(srt_epoll_uwait(eid, &broken, 1, 10000), 1);
        srt_epoll_release(eid);
        ASSERT_EQ(srt_getsockstate(m_accepted), SRTS_BROKEN);

        int pending = 0, len = sizeof pending;
        ASSERT_NE(srt_getsockflag(m_accepted, SRTO_RCVDATA, &pending, &len), SRT_ERROR);
        ASSERT_EQ(pending, MSG_COUNT);
    }

    // Every closed connection wakes up the garbage collector. Its pass is also
    // made directly, because wake-ups that come in quick succession may merge.
    void closeOtherConnection()
    {
        EXPECT_NE(srt_close(srt_create_socket()), SRT_ERROR);
        m_mock.checkBrokenSockets();
    }

    // The application neither reads nor closes.
    void expectDroppedInTime(const std::function<void()>& meanwhile)
    {
        // Shortened from 60 seconds.
        ASSERT_TRUE(m_mock.setSocket(m_accepted));
        m_mock.setBrokenCounter(2);

        const steady_clock::time_point deadline = m_left + seconds_from(20);
        while (srt_getsockstate(m_accepted) == SRTS_BROKEN && steady_clock::now() < deadline)
        {
            meanwhile();
            std::this_thread::sleep_for(std::chrono::milliseconds(5));
        }
        const steady_clock::duration kept = steady_clock::now() - m_left;

        EXPECT_NE(srt_getsockstate(m_accepted), SRTS_BROKEN) << "the unread data is kept without a limit";
        EXPECT_GE(count_milliseconds(kept), 2000) << "the unread data has been dropped too early";
    }
};

TEST_F(DepartedPeer, KeepsUnreadDataWhileOthersClose)
{
    deliverAndLeave(500);
    if (HasFatalFailure())
        return;

    for (int i = 0; i < 200; ++i)
        closeOtherConnection();

    ASSERT_EQ(srt_getsockstate(m_accepted), SRTS_BROKEN) << "the unread data has been dropped";

    // The messages become readable when their latency has passed.
    std::vector<int> received;
    const steady_clock::time_point deadline = steady_clock::now() + seconds_from(10);
    while (int(received.size()) < MSG_COUNT && steady_clock::now() < deadline)
    {
        char buf[SRT_LIVE_DEF_PLSIZE];
        if (srt_recv(m_accepted, buf, sizeof buf) == int(sizeof(int)))
            received.push_back(*reinterpret_cast<int*>(buf));
        else
            std::this_thread::sleep_for(std::chrono::milliseconds(5));
    }

    ASSERT_EQ(int(received.size()), MSG_COUNT);
    for (int i = 0; i < MSG_COUNT; ++i)
        EXPECT_EQ(received[i], i);
}

TEST_F(DepartedPeer, DropsUnreadDataWhenTimeIsUp)
{
    deliverAndLeave(100);
    if (HasFatalFailure())
        return;

    expectDroppedInTime([this] { closeOtherConnection(); });
}

TEST_F(DepartedPeer, DropsUnreadDataWhilePeerRepeatsHandshake)
{
    deliverAndLeave(100);
    if (HasFatalFailure())
        return;

    // With a full accept queue the listener refuses a repeated handshake right
    // after it has dealt with the departed connection.
    const int eid = srt_epoll_create();
    const int events = SRT_EPOLL_IN;
    ASSERT_NE(srt_epoll_add_usock(eid, m_listener, &events), SRT_ERROR);
    sockaddr_any sa;
    int salen = sa.storage_size();
    ASSERT_NE(srt_getsockname(m_listener, sa.get(), &salen), SRT_ERROR);
    MAKE_UNIQUE_SOCK(waiting, "waiting", srt_create_socket());
    ASSERT_NE(srt_connect(waiting, sa.get(), salen), SRT_ERROR) << srt_getlasterror_str();
    SRT_EPOLL_EVENT queued;
    ASSERT_EQ(srt_epoll_uwait(eid, &queued, 1, 10000), 1);
    srt_epoll_release(eid);

    const CUDTSocket* departed = m_mock.locateSocket(m_accepted);
    ASSERT_TRUE(departed != NULL);
    const sockaddr_any peer = departed->m_PeerAddr;
    const int32_t peer_id = departed->m_PeerID;
    const int32_t peer_isn = departed->m_iISN;

    bool matched = false;
    expectDroppedInTime([&] {
        CHandShake hs;
        hs.m_iID = peer_id;
        hs.m_iISN = peer_isn;
        int error = SRT_REJ_UNKNOWN;
        CUDT* existing = NULL;
        EXPECT_EQ(CUDT::uglobal().newConnection(m_listener, peer, CPacket(), (hs), (error), (existing)), -1);
        EXPECT_EQ(error, SRT_REJ_BACKLOG);
        matched = matched || departed->m_Status.load() == SRTS_CLOSED;
    });
    EXPECT_TRUE(matched) << "the handshake did not match the departed connection";
}
